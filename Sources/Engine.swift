import Foundation

enum Engine {
    static let keepCycles = 7
    private static let priority: [String: Int] = ["pmset": 0, "notify": 1, "probe": 2]

    /// 去重 + 近邻合并：pmset 精确事件优先，probe 事件在 ±3 秒内与其同类型则丢弃
    static func normalize(_ raw: [PTEvent]) -> [PTEvent] {
        let sorted = raw.sorted { a, b in
            if a.ts != b.ts { return a.ts < b.ts }
            return priority[a.source] ?? 9 < priority[b.source] ?? 9
        }
        var out: [PTEvent] = []
        for e in sorted {
            if let idx = out.lastIndex(where: { $0.type == e.type && abs($0.ts - e.ts) <= 3 }) {
                let prev = out[idx]
                let pPrev = priority[prev.source] ?? 9
                let pCur = priority[e.source] ?? 9
                if pPrev <= pCur { continue }
                out.remove(at: idx)
            }
            out.append(e)
        }
        return out
    }

    static func compute(_ raw: [PTEvent], now: Int) -> [PTCycle] {
        let evs = normalize(raw)
        let switches = evs.filter { $0.type == "ac_to_batt" || $0.type == "batt_to_ac" }
        guard !switches.isEmpty else { return [] }

        // 兼容历史库：若从未记录 batt_to_ac，则退化为仅按断电切分（全部视为电池段）
        let points = switches.contains(where: { $0.type == "batt_to_ac" })
            ? switches
            : switches.filter { $0.type == "ac_to_batt" }

        var startBattery: [Int: Int] = [:]
        for e in points {
            if startBattery[e.ts] == nil || e.battery >= 0 { startBattery[e.ts] = e.battery }
        }

        var all: [PTCycle] = []
        for (i, p) in points.enumerated() {
            let start = p.ts
            let isLast = i + 1 == points.count
            let end = isLast ? now : points[i + 1].ts
            guard end > start else { continue }

            let seg = evs.filter { $0.ts >= start && $0.ts < end }
            var screen = 0
            var pendingOn: Int? = nil
            var approx = false
            var hasGap = false

            for e in seg {
                if e.approx { approx = true }
                switch e.type {
                case "display_on":
                    if pendingOn == nil { pendingOn = e.ts }
                case "display_off":
                    if let on = pendingOn {
                        screen += max(0, e.ts - on)
                        pendingOn = nil
                    }
                case "gap":
                    hasGap = true
                    approx = true
                    if let on = pendingOn {
                        screen += max(0, e.ts - on)
                        pendingOn = nil
                    }
                default:
                    break
                }
            }
            if let on = pendingOn {
                screen += max(0, end - on)
            }
            screen = min(screen, end - start)

            let endBattery = seg.filter { $0.battery >= 0 }.last?.battery ?? -1
            all.append(PTCycle(
                kind: p.type == "batt_to_ac" ? "ac" : "batt",
                startTs: start,
                endTs: isLast ? nil : end,
                startBattery: startBattery[start] ?? -1,
                endBattery: endBattery,
                usageSec: end - start,
                screenSec: screen,
                approx: approx,
                note: hasGap ? "含采集缺口" : (approx ? "含近似时间戳" : "")
            ))
        }

        // 仅保留最近 7 个电池段，以及夹在其中（含当前进行中）的插电段
        guard let lastBattIdx = all.lastIndex(where: { $0.kind == "batt" }) else { return [] }
        let keepBattStart = all[0...lastBattIdx].filter { $0.kind == "batt" }
            .suffix(keepCycles).first?.startTs ?? 0
        return Array(all.filter { $0.startTs >= keepBattStart })
    }
}
