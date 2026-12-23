import Foundation
import CoreGraphics
import IOKit.ps

private var iopsNotifyFlag = false
private func iopsCallback(_ ctx: UnsafeMutableRawPointer?) { iopsNotifyFlag = true }

final class Collector: @unchecked Sendable {
    let store: Store
    var onChange: (() -> Void)?
    private let queue = DispatchQueue(label: "com.local.powertrack.sync", qos: .utility)
    private let syncLock = NSLock()
    private var syncing = false
    private var timer: Timer?
    private var notifySource: CFRunLoopSource?

    private var lastDisplayOn: Bool?
    private var lastAC: Bool?
    private var lastTickAt: TimeInterval = 0
    private var lastSyncAt: TimeInterval = 0
    private var syncCount = 0

    init(store: Store) { self.store = store }

    func start() {
        syncFromPmset(reason: "initial") { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.refreshState()
                self.lastTickAt = Date().timeIntervalSince1970
                self.lastSyncAt = self.lastTickAt
                self.timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                    self?.tick()
                }
                self.timer?.tolerance = 0
                var ctx = 0
                if let src = IOPSNotificationCreateRunLoopSource(iopsCallback, &ctx)?.takeRetainedValue() {
                    CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
                    self.notifySource = src
                }
                self.publish()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let s = notifySource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .defaultMode) }
        notifySource = nil
    }

    private func displayIsOn() -> Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &ids, &count) == .success else { return false }
        for i in 0..<Int(count) {
            if CGDisplayIsAsleep(ids[i]) == 0 { return true }
        }
        return false
    }

    private func powerState() -> (ac: Bool, battery: Int) {
        guard let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snap)?.takeRetainedValue() as? [CFTypeRef] else {
            return (false, -1)
        }
        for s in list {
            guard let d = IOPSGetPowerSourceDescription(snap, s)?.takeUnretainedValue() as? [String: Any] else { continue }
            let state = d[kIOPSPowerSourceStateKey as String] as? String ?? ""
            let cur = d[kIOPSCurrentCapacityKey as String] as? Int ?? -1
            return (state == (kIOPSACPowerValue as String), cur)
        }
        return (false, -1)
    }

    private func refreshState() {
        lastDisplayOn = displayIsOn()
        let p = powerState()
        lastAC = p.ac
    }

    private func tick() {
        let now = Date().timeIntervalSince1970
        var changed = false

        if lastTickAt > 0 && now - lastTickAt > 300 {
            store.insertEvent(PTEvent(ts: Int(lastTickAt) + 1, type: "gap", source: "probe", battery: -1, approx: true))
            changed = true
        }

        let disp = displayIsOn()
        let power = powerState()
        let ts = Int(now)

        if let prev = lastDisplayOn, prev != disp {
            store.insertEvent(PTEvent(ts: ts, type: disp ? "display_on" : "display_off", source: "probe", battery: power.battery, approx: true))
            changed = true
            syncFromPmset(reason: "display_change")
        }
        if let prevAC = lastAC, prevAC != power.ac {
            if prevAC && !power.ac {
                store.insertEvent(PTEvent(ts: ts, type: "ac_to_batt", source: "probe", battery: power.battery, approx: true))
            } else if !prevAC && power.ac {
                store.insertEvent(PTEvent(ts: ts, type: "batt_to_ac", source: "probe", battery: power.battery, approx: true))
            }
            changed = true
            syncFromPmset(reason: "power_change")
        }
        lastDisplayOn = disp
        lastAC = power.ac
        lastTickAt = now

        if iopsNotifyFlag {
            iopsNotifyFlag = false
            syncFromPmset(reason: "iops_notify")
        }
        if now - lastSyncAt >= 120 {
            lastSyncAt = now
            syncFromPmset(reason: "periodic")
        }
        if changed { publish() }
    }

    func syncFromPmset(reason: String, completion: (() -> Void)? = nil) {
        syncLock.lock()
        if syncing { syncLock.unlock(); completion?(); return }
        syncing = true
        syncLock.unlock()

        queue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.syncLock.lock(); self.syncing = false; self.syncLock.unlock()
                completion?()
            }
            guard let output = self.runPmset() else { return }
            let events = Self.parsePmset(output)
            for e in events { self.store.insertEvent(e) }
            self.recompute()
            self.syncCount += 1
            if self.syncCount % 10 == 0 { self.store.checkpointIfNeeded() }
            DispatchQueue.main.async { [weak self] in self?.publish() }
        }
    }

    func recompute() {
        let now = Int(Date().timeIntervalSince1970)
        let cycles = Engine.compute(store.events(), now: now)
        store.saveCycles(cycles)
        if let first = cycles.first { store.pruneEvents(beforeTs: first.startTs) }
    }

    private func publish() {
        if Thread.isMainThread { onChange?() }
        else { DispatchQueue.main.async { [weak self] in self?.onChange?() } }
    }

    /// 绝对路径 + 参数数组，15 秒超时，无 shell
    private func runPmset() -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-g", "log"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let killer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
        queue.asyncAfter(deadline: .now() + 15, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        killer.cancel()
        guard proc.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func parsePmset(_ text: String) -> [PTEvent] {
        var out: [PTEvent] = []
        let chRe = try? NSRegularExpression(pattern: "Charge:\\s*(\\d{1,3})", options: [])
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        fmt.timeZone = TimeZone.current

        func parseTs(_ line: String) -> Int? {
            guard let range = line.range(of: "^(\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}:\\d{2})", options: .regularExpression) else { return nil }
            guard let d = fmt.date(from: String(line[range])) else { return nil }
            return Int(d.timeIntervalSince1970)
        }
        func charge(_ line: String) -> Int {
            guard let re = chRe else { return -1 }
            let ns = line as NSString
            let m = re.matches(in: line, range: NSRange(location: 0, length: ns.length))
            if let m = m.first, m.numberOfRanges > 1 {
                return Int(ns.substring(with: m.range(at: 1))) ?? -1
            }
            return -1
        }

        var acTs: Int? = nil
        var battTs: Int? = nil
        var lines: [String] = []
        text.enumerateLines { l, _ in lines.append(l) }
        lines.sort { a, b in
            guard let ta = parseTs(a), let tb = parseTs(b) else { return false }
            return ta < tb
        }

        for line in lines {
            guard let ts = parseTs(line) else { continue }
            let bat = charge(line)
            if line.contains("Display is turned on") {
                out.append(PTEvent(ts: ts, type: "display_on", source: "pmset", battery: -1, approx: false))
            } else if line.contains("Display is turned off") {
                out.append(PTEvent(ts: ts, type: "display_off", source: "pmset", battery: -1, approx: false))
            } else if line.contains("Using AC") {
                if let b = battTs, ts - b <= 60 {
                    out.append(PTEvent(ts: ts, type: "batt_to_ac", source: "pmset", battery: bat, approx: false))
                }
                acTs = ts
                battTs = nil
            } else if line.contains("Using BATT") || line.contains("Using Batt") {
                if let ac = acTs, ts - ac <= 60 {
                    out.append(PTEvent(ts: ts, type: "ac_to_batt", source: "pmset", battery: bat, approx: false))
                }
                acTs = nil
                battTs = ts
            }
        }
        return out
    }
}
