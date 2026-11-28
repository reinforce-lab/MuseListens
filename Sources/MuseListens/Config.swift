import Foundation

enum Config {
    static let appName = "MuseListens"
    static let subsystem = "local.muse.muselistens"

    /// CSV/DBのスキーマ版。列の意味や追加・削除をしたら上げる。
    static let schemaVersion = 3

    /// dBFS → 推定dB の換算オフセット。DeciBarと同じ値にして、過去記録と数値を揃える。
    /// 証拠層: 1秒ごとに残す分類器ラベルの基準（確からしさの下限と件数の上限）
    static let labelsMinConfidence = 0.05
    static let labelsMaxCount = 5
    static let calibrationOffset: Double = 100
    /// 記録上の下限。これ未満は下限値に丸める（種類別の列は空欄にする）。
    static let floorDB: Double = 20

    /// 分類器の窓（秒）と重なり率。1秒窓・0.5重なり → 0.5秒ごとに結果。
    static let classifierWindow: Double = 1.0
    static let classifierOverlap: Double = 0.5
    /// この確からしさ以上で、その種類が「鳴っている」とみなす（声・機械・その他）。
    static let classPresenceThreshold: Double = 0.3
    /// 「その他」は雑多なラベルの寄せ集めなので、少し厳しめにする。
    static let otherPresenceThreshold: Double = 0.5

    /// 衝撃音（波形の形）の判定。10msフレームの最大と中央値の差（dB）。
    static let impactCrestDB: Double = 15
    /// 衝撃音として扱う最小の短時間レベル（10msフレーム最大、推定dB）。
    static let impactMinFrameDB: Double = 55
    /// 分類器が衝撃系ラベルを出したときに要求する、緩めの差（dB）。
    static let impactCrestWithLabelDB: Double = 8
    /// 立ち上がり（直前30msの最小からの上昇, dB）と減衰（80ms後までの低下, dB）。
    static let impactRiseDB: Double = 12
    static let impactDecayDB: Double = 10

    /// イベント抽出の条件（種類ごと）。
    struct EventRule: Sendable {
        let thresholdDB: Double
        let minDuration: Int   // 秒
        let gapTolerance: Int  // この秒数以内の途切れは同じ区間とみなす
    }
    static let eventRules: [SoundClass: EventRule] = [
        .voice: EventRule(thresholdDB: 55, minDuration: 2, gapTolerance: 2),
        .impact: EventRule(thresholdDB: 65, minDuration: 1, gapTolerance: 0),
        .mechanical: EventRule(thresholdDB: 50, minDuration: 5, gapTolerance: 3),
        .other: EventRule(thresholdDB: 60, minDuration: 3, gapTolerance: 2),
    ]

    /// 「生活音があった秒」の判定（在室推定・最初/最後の音・要約に使う）。
    /// 声が activityVoiceDB 以上、衝撃音あり、または全体が activityDB 以上。
    /// 空調・空気清浄機だけの状態（40〜45dB）は生活音に数えない。
    static let activityDB: Double = 50
    static let activityVoiceDB: Double = 45
    /// この時間内に生活音があれば「在室」と推定する（秒）。
    static let presenceWindow = 600
    /// 区間にまとめるとき、これより短い区間は直前の区間に吸収する（秒）。
    static let minSegmentSeconds = 3
    /// 状態ファイルの更新間隔（秒）。
    static let stateInterval: TimeInterval = 60

    /// 時刻と日の区切りはMacのタイムゾーンに従う（日本なら +09:00）。
    /// MUSELISTENS_TZ（例: Asia/Tokyo）で固定できる。
    static let timeZone: TimeZone = ProcessInfo.processInfo.environment["MUSELISTENS_TZ"].flatMap(TimeZone.init(identifier:)) ?? .current

    static var baseDirectory: URL {
        // 検証用に保存先を差し替えられる（例: MUSELISTENS_HOME=/tmp/x MuseListens --ingest a.wav）
        if let override = ProcessInfo.processInfo.environment["MUSELISTENS_HOME"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(appName, isDirectory: true)
    }
    static var databaseURL: URL { baseDirectory.appendingPathComponent("muselistens.sqlite") }
    static var stateURL: URL { baseDirectory.appendingPathComponent("state.json") }
    static var exportDirectory: URL { baseDirectory.appendingPathComponent("exports", isDirectory: true) }
}

enum DB {
    static func fromMeanSquare(_ ms: Double) -> Double {
        max(Config.floorDB, 10 * log10(max(ms, 1e-12)) + Config.calibrationOffset)
    }
    static func fromAmplitude(_ a: Double) -> Double {
        max(Config.floorDB, 20 * log10(max(a, 1e-6)) + Config.calibrationOffset)
    }
    static func toMeanSquare(_ db: Double) -> Double {
        pow(10, (db - Config.calibrationOffset) / 10)
    }
}

enum TimeFormat {
    /// 例: 2026-11-28T07:38:12+09:00
    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = Config.timeZone
        return f
    }()

    static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = Config.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = Config.timeZone
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = Config.timeZone
        return c
    }

    /// 日本時間のその日の [開始, 翌日開始) をUNIX秒で返す。
    static func dayRange(_ day: String) -> (Int, Int)? {
        guard let d = self.day.date(from: day) else { return nil }
        let start = calendar.startOfDay(for: d)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        return (Int(start.timeIntervalSince1970), Int(end.timeIntervalSince1970))
    }
}
