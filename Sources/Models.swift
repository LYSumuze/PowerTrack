import Foundation

struct PTEvent {
    let ts: Int
    let type: String
    let source: String
    let battery: Int
    let approx: Bool
}

struct PTCycle {
    var kind: String = "batt"   // "batt" 电池供电段 / "ac" 插电供电段
    var startTs: Int
    var endTs: Int?
    var startBattery: Int
    var endBattery: Int
    var usageSec: Int
    var screenSec: Int
    var approx: Bool
    var note: String
}

func fmtDuration(_ sec: Int) -> String {
    let s = max(0, sec)
    let h = s / 3600, m = (s % 3600) / 60, r = s % 60
    if h > 0 { return "\(h)小时\(m)分" }
    if m > 0 { return "\(m)分\(r)秒" }
    return "\(r)秒"
}

func fmtDurationCompact(_ sec: Int) -> String {
    let s = max(0, sec)
    let h = s / 3600, m = (s % 3600) / 60
    if h > 0 { return String(format: "%d:%02d", h, m) }
    return "\(m)分"
}

func fmtClock(_ ts: Int) -> String {
    let d = Date(timeIntervalSince1970: TimeInterval(ts))
    let f = DateFormatter()
    f.dateFormat = "MM-dd HH:mm"
    return f.string(from: d)
}
