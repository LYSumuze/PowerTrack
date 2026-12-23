import Foundation
import AppKit
import SwiftUI
import ServiceManagement
import IOKit.ps

final class Prefs: ObservableObject {
    static let allFields: [(String, String)] = [
        ("usage", "使用时间"), ("screen", "亮屏时间"), ("battery", "电量"),
        ("cycle", "周期序号"), ("since", "断电时刻"),
        ("ac_usage", "插电使用"), ("ac_screen", "插电亮屏")
    ]
    static let separatorOptions: [(String, String)] = [
        (" · ", "圆点 ·"), (" | ", "竖线 |"), ("  ", "空格")
    ]
    @Published var fields: [String]
    @Published var separator: String
    @Published var launchAtLogin: Bool
    var onChange: (() -> Void)?
    private let ud = UserDefaults.standard

    init() {
        // 已明确保存过（含全部取消的 []）则尊重用户选择；仅首次安装使用默认字段
        if let saved = ud.array(forKey: "fields") as? [String] {
            fields = saved.filter { key in Prefs.allFields.contains { $0.0 == key } }
        } else {
            fields = ["usage", "screen"]
        }
        separator = ud.string(forKey: "separator") ?? " · "
        launchAtLogin = ud.bool(forKey: "launchAtLogin")
    }
    func save() {
        ud.set(fields, forKey: "fields")
        ud.set(separator, forKey: "separator")
        ud.set(launchAtLogin, forKey: "launchAtLogin")
        // 偏好变更后立即通知菜单栏刷新，避免等待定时刷新
        if Thread.isMainThread {
            onChange?()
        } else {
            DispatchQueue.main.async { [weak self] in self?.onChange?() }
        }
    }
}

struct PanelView: View {
    let cycles: [PTCycle]
    let battery: Int
    let statusText: String
    let onSync: () -> Void
    let onSettings: () -> Void

    private var battCycles: [PTCycle] { cycles.filter { $0.kind == "batt" } }
    private var acCycles: [PTCycle] { cycles.filter { $0.kind == "ac" } }

    /// 最近一次已完成充电：插电时刻 + 随后拔电时的电量（即下一电池段起点电量）
    private var lastCharge: (startTs: Int, level: Int)? {
        guard let curIdx = cycles.indices.last else { return nil }
        guard let acIdx = cycles[..<curIdx].lastIndex(where: { $0.kind == "ac" }) else { return nil }
        let after = cycles[(acIdx + 1)...].first(where: { $0.kind == "batt" })
        return (cycles[acIdx].startTs, after?.startBattery ?? -1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let cur = cycles.last {
                Text(cur.kind == "ac" ? "当前插电" : "当前电池周期")
                    .font(.caption).foregroundColor(.secondary)
                HStack(spacing: 20) {
                    VStack(alignment: .leading) {
                        Text(cur.kind == "ac" ? "插电使用" : "使用时间")
                            .font(.caption).foregroundColor(.secondary)
                        Text(fmtDuration(cur.usageSec)).font(.title3).fontWeight(.medium)
                    }
                    VStack(alignment: .leading) {
                        Text(cur.kind == "ac" ? "插电亮屏" : "亮屏时间")
                            .font(.caption).foregroundColor(.secondary)
                        Text(fmtDuration(cur.screenSec)).font(.title3).fontWeight(.medium)
                    }
                }
                if let lc = lastCharge {
                    Text("上次充电 \(fmtClock(lc.startTs)) · 充至 \(lc.level >= 0 ? "\(lc.level)%" : "--")")
                        .font(.caption).foregroundColor(.secondary)
                } else {
                    Text("上次充电 暂无记录 · 充至 --")
                        .font(.caption).foregroundColor(.secondary)
                }
                Text("\(cur.kind == "ac" ? "插电" : "断电") \(fmtClock(cur.startTs)) · 电量 \(battery >= 0 ? "\(battery)%" : "--") · \(statusText)")
                    .font(.caption).foregroundColor(.secondary)
                if cur.kind == "ac", let lastBatt = battCycles.last {
                    Text("上次电池周期（已冻结）：使用 \(fmtDurationCompact(lastBatt.usageSec)) · 亮屏 \(fmtDurationCompact(lastBatt.screenSec))")
                        .font(.caption2).foregroundColor(.secondary)
                }
            } else {
                Text("暂无周期数据，正在采集…").font(.subheadline).foregroundColor(.secondary)
            }

            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !battCycles.isEmpty {
                        Text("最近 \(min(battCycles.count, 7)) 个电池周期")
                            .font(.caption).foregroundColor(.secondary)
                        ForEach(Array(battCycles.reversed().enumerated()), id: \.offset) { _, c in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(fmtClock(c.startTs)) → \(c.endTs.map { fmtClock($0) } ?? "现在")")
                                        .font(.caption)
                                    if !c.note.isEmpty {
                                        Text(c.note).font(.caption2).foregroundColor(.orange)
                                    }
                                }
                                Spacer()
                                Text("使用 \(fmtDurationCompact(c.usageSec))  亮屏 \(fmtDurationCompact(c.screenSec))")
                                    .font(.caption)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    if !acCycles.isEmpty {
                        Divider()
                        Text("插电时段（单独统计）")
                            .font(.caption).foregroundColor(.secondary)
                        ForEach(Array(acCycles.reversed().enumerated()), id: \.offset) { _, c in
                            HStack {
                                Text("\(fmtClock(c.startTs)) → \(c.endTs.map { fmtClock($0) } ?? "现在")")
                                    .font(.caption)
                                Spacer()
                                Text("使用 \(fmtDurationCompact(c.usageSec))  亮屏 \(fmtDurationCompact(c.screenSec))")
                                    .font(.caption)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }.frame(maxHeight: 220)

            Divider()
            HStack {
                Button("立即校对") { onSync() }
                Button("设置…") { onSettings() }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
            }.font(.caption)
        }
        .padding(14)
        .frame(width: 320)
    }
}

struct SettingsView: View {
    @ObservedObject var prefs: Prefs
    let onClose: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("菜单栏显示设置").font(.headline)
            Text("勾选要显示的字段，可调整顺序（右键菜单栏图标也可快速勾选）")
                .font(.caption).foregroundColor(.secondary)
            ForEach(Prefs.allFields, id: \.0) { key, label in
                HStack {
                    Button(action: {
                        if let i = prefs.fields.firstIndex(of: key) {
                            prefs.fields.remove(at: i)
                            prefs.save()
                        } else {
                            prefs.fields.append(key)
                            prefs.save()
                        }
                    }) {
                        Image(systemName: prefs.fields.contains(key) ? "checkmark.square.fill" : "square")
                    }.buttonStyle(.plain)
                    Text(label).font(.body)
                    Spacer()
                    if let i = prefs.fields.firstIndex(of: key) {
                        Button("↑") { if i > 0 { prefs.fields.swapAt(i, i - 1); prefs.save() } }.disabled(i == 0)
                        Button("↓") { if i < prefs.fields.count - 1 { prefs.fields.swapAt(i, i + 1); prefs.save() } }.disabled(i == prefs.fields.count - 1)
                    }
                }
            }
            HStack {
                Text("分隔符").font(.caption)
                ForEach(Prefs.separatorOptions, id: \.0) { sep, label in
                    if prefs.separator == sep {
                        Button(label) { prefs.separator = sep; prefs.save() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button(label) { prefs.separator = sep; prefs.save() }
                            .buttonStyle(.bordered)
                    }
                }
            }
            Divider()
            Toggle("登录时自动启动", isOn: $prefs.launchAtLogin)
                .onChange(of: prefs.launchAtLogin) { _, newVal in
                    prefs.save()
                    if newVal { try? SMAppService.mainApp.register() }
                    else { try? SMAppService.mainApp.unregister() }
                }
            Text("口径：电池段与插电段分别统计，使用时间 = 该段自然经过（含熄屏/睡眠），亮屏时间 = 屏幕点亮累计。插电时电池段冻结，插电段实时累计。仅保留最近 7 个电池周期，数据存本地不联网。")
                .font(.caption2).foregroundColor(.secondary)
            HStack { Spacer(); Button("完成") { onClose() }.keyboardShortcut(.defaultAction) }
        }
        .padding(16)
        .frame(width: 360)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var settingsWindow: NSWindow?
    private var store: Store!
    private var collector: Collector!
    private var prefs = Prefs()
    private var activity: NSObjectProtocol?
    private var monitor: Any?
    private var globalMonitor: Any?
    private var uiTimer: Timer?
    private var contextMenu: NSMenu?
    private lazy var menuOtterImage: NSImage? = {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let name = scale > 1 ? "MenuOtterTemplate@2x" : "MenuOtterTemplate"
        guard let path = Bundle.main.path(forResource: name, ofType: "png"),
              let img = NSImage(contentsOfFile: path) else { return nil }
        img.isTemplate = true
        img.size = NSSize(width: 18, height: 18)
        return img
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "PowerTrack 屏幕状态采样"
        )
        let dataPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PowerTrack/events.sqlite").path
        do {
            store = try Store(path: dataPath)
        } catch {
            NSLog("PowerTrack: 数据库打开失败: \(error.localizedDescription)")
            NSApp.terminate(nil)
            return
        }
        collector = Collector(store: store)
        collector.onChange = { [weak self] in self?.refresh() }
        prefs.onChange = { [weak self] in self?.refresh() }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "统计中"
        statusItem.button?.toolTip = "PowerTrack · 电池使用统计（左键详情 / 右键设置）"
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)

        popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 320, height: 420)

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown]) { [weak self] event in
            guard let self = self, let btn = self.statusItem.button, event.window === btn.window else { return event }
            self.showContextMenu()
            return nil
        }
        // 详情弹窗打开时，点击菜单栏按钮以外的任何区域都立即关闭，避免点空白关不掉
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self = self else { return }
            let loc = NSEvent.mouseLocation
            if let btn = self.statusItem.button, let win = btn.window, win.frame.contains(loc) { return }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.popover.isShown else { return }
                self.popover.performClose(nil)
            }
        }

        // 每秒只刷新菜单栏文字，让时长读数实时跳动；不重建详情弹窗，避免滚动位置被重置
        uiTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.refreshTitle() }
        collector.start()
        refresh()
    }

    private func currentCycles() -> [PTCycle] {
        Engine.compute(store.events(), now: Int(Date().timeIntervalSince1970))
    }

    private func refresh() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            return
        }
        let cycles = currentCycles()
        applyTitle(cycles: cycles)
        if popover.isShown { updatePopover(cycles: cycles) }
    }

    private func refreshTitle() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.refreshTitle() }
            return
        }
        applyTitle(cycles: currentCycles())
    }

    private func applyTitle(cycles: [PTCycle]) {
        let battCycles = cycles.filter { $0.kind == "batt" }
        let acCycles = cycles.filter { $0.kind == "ac" }
        // 电池段取最近一个：插电时它是已结束的周期，数字自然冻结；插电段取最近一个，插电时实时累计
        let battRef = battCycles.last
        let acRef = acCycles.last
        let parts: [String] = battRef.map { c in
            prefs.fields.compactMap { key in
                switch key {
                case "usage": return "使用 \(fmtDurationCompact(c.usageSec))"
                case "screen": return "亮屏 \(fmtDurationCompact(c.screenSec))"
                case "ac_usage": return "插电 \(fmtDurationCompact(acRef?.usageSec ?? 0))"
                case "ac_screen": return "插电亮屏 \(fmtDurationCompact(acRef?.screenSec ?? 0))"
                case "battery": return batteryText()
                case "cycle": return "第\(battCycles.count)周期"
                case "since": return fmtClock(c.startTs)
                default: return nil
                }
            }
        } ?? ["统计中"]
        // 全不选字段时显示黑白海獭模板图标，避免菜单栏图标消失导致无法唤回
        let title = parts.joined(separator: prefs.separator)
        if title.isEmpty {
            statusItem.button?.image = menuOtterImage
            statusItem.button?.title = ""
        } else {
            statusItem.button?.image = nil
            statusItem.button?.title = title
        }
    }

    private func batteryText() -> String {
        guard let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snap)?.takeRetainedValue() as? [CFTypeRef] else { return "--" }
        for s in list {
            if let d = IOPSGetPowerSourceDescription(snap, s)?.takeUnretainedValue() as? [String: Any] {
                return "\(d[kIOPSCurrentCapacityKey as String] as? Int ?? -1)%"
            }
        }
        return "--"
    }

    private func updatePopover(cycles: [PTCycle]) {
        let last = cycles.last
        let status = last?.note.isEmpty == false ? "含近似/缺口" : "精确"
        let bat = Int(batteryText().replacingOccurrences(of: "%", with: "")) ?? -1
        popover.contentViewController = NSHostingController(rootView: PanelView(
            cycles: cycles, battery: bat, statusText: status,
            onSync: { [weak self] in self?.collector.syncFromPmset(reason: "manual") },
            onSettings: { [weak self] in self?.openSettings() }
        ))
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil) }
        else if let btn = statusItem.button {
            // 详情弹窗与设置窗口互斥，避免两层界面叠在一起
            if settingsWindow?.isVisible == true { settingsWindow?.close() }
            updatePopover(cycles: currentCycles())
            popover.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
        }
    }

    private func showContextMenu() {
        if popover.isShown { popover.performClose(nil) }
        let menu = NSMenu()
        menu.addItem(withTitle: "显示详情", action: #selector(togglePopover), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        for (key, label) in Prefs.allFields {
            let item = NSMenuItem(title: label, action: #selector(toggleField(_:)), keyEquivalent: "")
            item.representedObject = key
            item.state = prefs.fields.contains(key) ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(NSMenuItem.separator())
        let sepMenu = NSMenu(title: "分隔符")
        for (sep, label) in Prefs.separatorOptions {
            let item = NSMenuItem(title: label, action: #selector(chooseSeparator(_:)), keyEquivalent: "")
            item.representedObject = sep
            item.state = prefs.separator == sep ? .on : .off
            item.target = self
            sepMenu.addItem(item)
        }
        let sepItem = NSMenuItem(title: "分隔符", action: nil, keyEquivalent: "")
        sepItem.submenu = sepMenu
        menu.addItem(sepItem)
        menu.addItem(withTitle: "立即校对", action: #selector(manualSync), keyEquivalent: "")
        menu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: "")
        menu.addItem(withTitle: "退出", action: #selector(quit), keyEquivalent: "q")
        for item in menu.items { item.target = self }
        menu.delegate = self
        contextMenu = menu   // 菜单弹出期间强持有，避免回调时对象已释放
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        if contextMenu === menu { contextMenu = nil }
    }

    @objc private func toggleField(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        if let i = prefs.fields.firstIndex(of: key) { prefs.fields.remove(at: i) }
        else { prefs.fields.append(key) }
        prefs.save()
        refresh()
    }

    @objc private func chooseSeparator(_ sender: NSMenuItem) {
        guard let sep = sender.representedObject as? String else { return }
        prefs.separator = sep
        prefs.save()
        refresh()
    }

    @objc private func manualSync() { collector.syncFromPmset(reason: "manual") }
    @objc private func openSettings() {
        if popover.isShown { popover.performClose(nil) }
        if let w = settingsWindow, w.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }
        // 关闭后的 NSWindow 不能复用，重建新窗口；isReleasedWhenClosed=false 避免 ARC 下过度释放
        settingsWindow?.delegate = nil
        settingsWindow = nil
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 400),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.title = "PowerTrack 设置"
        w.contentView = NSHostingView(rootView: SettingsView(prefs: prefs, onClose: { [weak self] in
            self?.settingsWindow?.close()
            self?.refresh()
        }))
        w.center()
        settingsWindow = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === settingsWindow {
            settingsWindow?.delegate = nil
            settingsWindow = nil
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        collector.stop()
        if let m = monitor { NSEvent.removeMonitor(m) }
        if let gm = globalMonitor { NSEvent.removeMonitor(gm) }
        uiTimer?.invalidate()
        store.checkpointIfNeeded()
    }
}

