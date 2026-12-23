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
        let starts = evs.filter { $0.type == "ac_to_batt" }.map { $0.ts }
        guard !starts.isEmpty else { return [] }

        // 每个起点的电量
        var startBattery: [Int: Int] = [:]
        for e in evs where e.type == "ac_to_batt" {
            if startBattery[e.ts] == nil || e.battery >= 0 { startBattery[e.ts] = e.battery }
        }

        var cycles: [PTCycle] = []
        for (i, start) in starts.enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1] : now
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
            cycles.append(PTCycle(
                startTs: start,
                endTs: i + 1 < starts.count ? end : nil,
                startBattery: startBattery[start] ?? -1,
                endBattery: endBattery,
                usageSec: end - start,
                screenSec: screen,
                approx: approx,
                note: hasGap ? "含采集缺口" : (approx ? "含近似时间戳" : "")
            ))
        }
        return Array(cycles.suffix(keepCycles))
    }
}
