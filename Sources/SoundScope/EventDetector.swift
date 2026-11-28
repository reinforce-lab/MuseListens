import Foundation

/// 1秒レコードの列から、種類ごとの「一定レベル超えが一定時間続いた区間」を切り出す。
final class EventDetector {
    private struct Active {
        var start: Int
        var lastAbove: Int
        var maxDB: Double
        var energySum: Double
        var count: Int
    }
    private var active: [SoundClass: Active] = [:]
    private let rules = Config.eventRules

    /// レコードを1つ入れ、確定したイベントを返す。
    func feed(_ r: SecondRecord) -> [SoundEvent] {
        let t = r.unixSeconds
        var out: [SoundEvent] = []
        for c in SoundClass.allCases {
            guard let rule = rules[c] else { continue }
            if let a = active[c], t - a.lastAbove > rule.gapTolerance + 1 {
                if let e = close(c, a, rule) { out.append(e) }
                active[c] = nil
            }
            guard let v = r.classDB[c], v >= rule.thresholdDB else { continue }
            if var a = active[c] {
                a.lastAbove = t
                a.maxDB = max(a.maxDB, v)
                a.energySum += DB.toMeanSquare(v)
                a.count += 1
                active[c] = a
            } else {
                active[c] = Active(start: t, lastAbove: t, maxDB: v, energySum: DB.toMeanSquare(v), count: 1)
            }
        }
        return out
    }

    /// 進行中の区間をすべて閉じる（終了時・ファイル解析の最後）。
    func flush() -> [SoundEvent] {
        var out: [SoundEvent] = []
        for (c, a) in active { if let rule = rules[c], let e = close(c, a, rule) { out.append(e) } }
        active.removeAll()
        return out.sorted { $0.start < $1.start }
    }

    private func close(_ c: SoundClass, _ a: Active, _ rule: Config.EventRule) -> SoundEvent? {
        let duration = a.lastAbove - a.start + 1
        guard duration >= rule.minDuration else { return nil }
        return SoundEvent(
            start: Date(timeIntervalSince1970: TimeInterval(a.start)),
            end: Date(timeIntervalSince1970: TimeInterval(a.lastAbove + 1)),
            soundClass: c,
            maxDB: a.maxDB,
            avgDB: DB.fromMeanSquare(a.energySum / Double(a.count))
        )
    }
}
