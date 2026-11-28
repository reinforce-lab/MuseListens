import Foundation

/// DBから読んだ1秒レコード（数値のみ）。
struct StoredSample: Sendable {
    let ts: Int
    let overallDB: Double
    let peakDB: Double
    let classDB: [SoundClass: Double]
    let dominant: String

    /// 生活音があった秒か（空調・空気清浄機だけの状態は含めない）。
    var isActivity: Bool {
        (classDB[.voice] ?? 0) >= Config.activityVoiceDB || classDB[.impact] != nil || overallDB >= Config.activityDB
    }
}

/// 区間（セグメント）と日次要約の計算。日次CSVと状態ファイルで同じ計算を使う。
enum DayAnalysis {
    struct Segment {
        var start: Int
        var end: Int          // 排他的
        var mainClass: String
        var energySum: Double
        var count: Int
        var maxDB: Double

        var duration: Int { end - start }
        var avgDB: Double { DB.fromMeanSquare(energySum / Double(max(count, 1))) }

        mutating func absorb(_ o: Segment) {
            end = o.end
            energySum += o.energySum
            count += o.count
            maxDB = max(maxDB, o.maxDB)
        }
    }

    /// 同じ dominant_class が続く秒を1区間にまとめる。
    /// 短い区間（minSegmentSeconds 未満）は直前の区間に吸収し、吸収で同じ種類が隣り合えばつなぐ。
    /// 記録の途切れ（アプリ停止など）では必ず区間を切る。レベルは overall_db。
    static func segments(_ samples: [StoredSample]) -> [Segment] {
        var raw: [Segment] = []
        for s in samples {
            let e = DB.toMeanSquare(s.overallDB)
            if var last = raw.last, last.end == s.ts, last.mainClass == s.dominant {
                last.end = s.ts + 1; last.energySum += e; last.count += 1; last.maxDB = max(last.maxDB, s.overallDB)
                raw[raw.count - 1] = last
            } else {
                raw.append(Segment(start: s.ts, end: s.ts + 1, mainClass: s.dominant, energySum: e, count: 1, maxDB: s.overallDB))
            }
        }
        var out: [Segment] = []
        for seg in raw {
            if var last = out.last, last.end == seg.start,
               seg.duration < Config.minSegmentSeconds || last.mainClass == seg.mainClass {
                last.absorb(seg)
                out[out.count - 1] = last
            } else {
                out.append(seg)
            }
        }
        return out
    }

    struct Stat {
        let item: String
        var seconds = 0
        var dominantSeconds: Int?
        var maxDB: Double?
        var energySum = 0.0
        var first: Int?
        var last: Int?
        var events: Int?

        var avgDB: Double? { seconds > 0 && maxDB != nil ? DB.fromMeanSquare(energySum / Double(seconds)) : nil }

        mutating func add(ts: Int, db: Double?) {
            seconds += 1
            if let db { maxDB = max(maxDB ?? db, db); energySum += DB.toMeanSquare(db) }
            if first == nil { first = ts }
            last = ts
        }
    }

    /// 日次要約の行: recorded / activity / voice / impact / mechanical / other / silence
    static func summary(_ samples: [StoredSample], eventCounts: [String: Int]) -> [Stat] {
        var recorded = Stat(item: "recorded")
        var activity = Stat(item: "activity")
        var perClass = Dictionary(uniqueKeysWithValues: SoundClass.allCases.map { ($0, Stat(item: $0.rawValue, dominantSeconds: 0)) })
        var silence = Stat(item: "silence", dominantSeconds: 0)
        for s in samples {
            recorded.add(ts: s.ts, db: s.overallDB)
            if s.isActivity { activity.add(ts: s.ts, db: s.overallDB) }
            for (c, v) in s.classDB { perClass[c]?.add(ts: s.ts, db: v) }
            if let c = SoundClass(rawValue: s.dominant) {
                perClass[c]?.dominantSeconds! += 1
            } else if s.dominant == "silence" {
                silence.add(ts: s.ts, db: nil)
                silence.dominantSeconds! += 1
            }
        }
        recorded.events = eventCounts.values.reduce(0, +)
        for c in SoundClass.allCases { perClass[c]?.events = eventCounts[c.rawValue] ?? 0 }
        return [recorded, activity] + SoundClass.allCases.map { perClass[$0]! } + [silence]
    }
}
