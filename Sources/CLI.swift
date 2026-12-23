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
    guard let cur = cycles.last else {
        print("暂无周期数据，等待首次断电记录。")
        return
    }
    let battCycles = cycles.filter { $0.kind == "batt" }
    let acCycles = cycles.filter { $0.kind == "ac" }
    print("PowerTrack · 电池与插电使用统计（本地事件库）")
    print("当前状态    \(cur.kind == "ac" ? "插电供电" : "电池供电")")
    print("起始时刻    \(fmtClock(cur.startTs))")
    print("使用时间    \(fmtDuration(cur.usageSec))   (该段自然经过, 含熄屏/睡眠)")
    print("亮屏时间    \(fmtDuration(cur.screenSec))")
    if cur.kind == "ac", let lastBatt = battCycles.last {
        print("上次电池周期（冻结）：使用 \(fmtDuration(lastBatt.usageSec))  亮屏 \(fmtDuration(lastBatt.screenSec))")
    }
    if !cur.note.isEmpty { print("数据提示    \(cur.note)") }
    if !battCycles.isEmpty {
        print("\n最近 \(min(battCycles.count, 7)) 个电池周期：")
        for (i, c) in battCycles.reversed().enumerated() {
            let end = c.endTs.map { fmtClock($0) } ?? "进行中"
            let note = c.note.isEmpty ? "" : " [\(c.note)]"
            print("  \(i + 1). \(fmtClock(c.startTs)) → \(end)  使用 \(fmtDurationCompact(c.usageSec))  亮屏 \(fmtDurationCompact(c.screenSec))\(note)")
        }
    }
    if !acCycles.isEmpty {
        print("\n插电时段（单独统计）：")
        for (i, c) in acCycles.reversed().enumerated() {
            let end = c.endTs.map { fmtClock($0) } ?? "进行中"
            print("  \(i + 1). \(fmtClock(c.startTs)) → \(end)  使用 \(fmtDurationCompact(c.usageSec))  亮屏 \(fmtDurationCompact(c.screenSec))")
        }
    }
}
