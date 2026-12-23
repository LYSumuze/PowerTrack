import Foundation

func runCLI() {
    let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/PowerTrack/events.sqlite").path
    guard FileManager.default.fileExists(atPath: path) else {
        print("尚无本地事件库，请先打开 PowerTrack 菜单栏 App 完成首次导入。")
        return
    }
    guard let store = try? Store(path: path) else {
        print("无法读取本地事件库。")
        return
    }
    let now = Int(Date().timeIntervalSince1970)
    let cycles = Engine.compute(store.events(), now: now)
    let battCycles = cycles.filter { $0.kind == "batt" }
    guard let cur = battCycles.last else {
        print("暂无周期数据，等待首次断电记录。")
        return
    }
    let isCharging = cycles.last?.kind == "ac"
    print("PowerTrack · 电池使用统计（本地事件库）")
    print("当前状态    \(isCharging ? "插电中（电池周期已冻结）" : "电池供电")")
    if let curIdx = cycles.firstIndex(where: { $0.kind == "batt" && $0.startTs == cur.startTs }),
       let acIdx = cycles[..<curIdx].lastIndex(where: { $0.kind == "ac" }) {
        let level = cycles[(acIdx + 1)...].first(where: { $0.kind == "batt" })?.startBattery ?? -1
        print("上次充电    \(fmtClock(cycles[acIdx].startTs)) · 充至 \(level >= 0 ? "\(level)%" : "--")")
    } else {
        print("上次充电    暂无记录 · 充至 --")
    }
    print("断电时刻    \(fmtClock(cur.startTs))")
    print("使用时间    \(fmtDuration(cur.usageSec))   (断电后自然经过, 含熄屏/睡眠)")
    print("亮屏时间    \(fmtDuration(cur.screenSec))")
    if !cur.note.isEmpty { print("数据提示    \(cur.note)") }
    if battCycles.count > 1 {
        print("\n最近 \(min(battCycles.count, 7)) 个电池周期：")
        for (i, c) in battCycles.reversed().enumerated() {
            let end = c.endTs.map { fmtClock($0) } ?? "进行中"
            let note = c.note.isEmpty ? "" : " [\(c.note)]"
            print("  \(i + 1). \(fmtClock(c.startTs)) → \(end)  使用 \(fmtDurationCompact(c.usageSec))  亮屏 \(fmtDurationCompact(c.screenSec))\(note)")
        }
    }
}
