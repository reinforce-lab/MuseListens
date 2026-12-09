import Foundation

/// Museが「今の状態」を取りに来るための小さなJSON（state.json）。約1分ごとに丸ごと書き換える。
/// `updated_at` が古ければ、Macが眠っているかアプリが止まっている。
struct StateFile: Codable {
    struct Current: Codable {
        var as_of: String?
        var dominant_class: String?
        var overall_db: Double?
    }
    struct LastMinute: Codable {
        var seconds: Int
        var avg_db: Double?
        var max_db: Double?
        var max_peak_db: Double?
        var dominant_class: String?
        /// 種類ごとの「鳴っていた秒数」（直近60秒）
        var class_seconds: [String: Int]
    }
    struct Presence: Codable {
        /// present / absent / unknown（記録が無い）
        var estimate: String
        var rule: String
        var minutes_since_activity: Int?
    }
    struct Today: Codable {
        var date: String
        var recorded_seconds: Int
        var activity_seconds: Int
        var first_activity_at: String?
        var last_activity_at: String?
        /// 種類ごとの「鳴っていた秒数」の累計
        var class_seconds: [String: Int]
        /// 種類ごとの「主体だった秒数」の累計（silence を含む）
        var dominant_seconds: [String: Int]
        var events: [String: Int]
    }
    struct Event: Codable {
        var start: String
        var end: String
        var `class`: String
        var max_db: Double
    }

    /// 入力デバイスの状態と、見失った時の記録（Issue #7）
    struct Input: Codable, Equatable {
        /// running / starting / waiting / lost
        var state: String
        var device: String?
        var device_usable: Bool
        var lost_at: String?
        /// not_listed / failed_to_start / no_audio
        var lost_reason: String?
        /// 見失った時点で、最後に使えていたデバイスが OS の一覧にあったか
        var listed_at_loss: Bool?
        var recovered_at: String?
        var attempts: Int
        var consecutive_failures: Int
        var last_attempt_at: String?
        var next_attempt_at: String?
        var last_error: String?
    }

    /// 音声入力のキーでシステムの出力音量を下げる仕組みの状態（#8, #10）
    struct Ducking: Codable, Equatable {
        /// idle / fading_out / ducked / fading_in
        var state: String
        var key_held: Bool
        var trigger_key: String
        /// granted / not_granted（入力監視）
        var key_permission: String
        var key_permission_help: String?
        var output_device: String?
        /// 今の出力音量（0〜1）
        var output_volume: Double?
        var volume_controllable: Bool
        /// 下げる前の音量と、下げた先（下げている間だけ）
        var original_volume: Double?
        var ducked_volume: Double?
        var ducked_at: String?
        var resume_at: String?
        var ducks_since_launch: Int
        var last_resume_at: String?
        /// restored / user_adjusted / device_changed / recovered_at_launch
        var last_restore: String?
    }

    var schema_version: Int
    var updated_at: String
    var monitoring: Bool
    var status: String
    var input: Input?
    var ducking: Ducking?
    var class_map: String
    var current: Current
    var last_minute: LastMinute
    var last_activity_at: String?
    var presence: Presence
    var today: Today
    var recent_events: [Event]

    /// 今日の記録（DB）と画面側の状態から組み立てる。
    static func build(now: Date, store: Store, monitoring: Bool, status: String, current: SecondRecord?,
                      input: Input? = nil, ducking: Ducking? = nil, classMapVersion: String = ClassMap.shared.version) -> StateFile {
        let nowTs = Int(now.timeIntervalSince1970)
        let day = TimeFormat.day.string(from: now)
        let (dayStart, dayEnd) = TimeFormat.dayRange(day)!
        // 在室判定のため、日付をまたいでも presenceWindow ぶんは遡る
        let from = min(dayStart, nowTs - Config.presenceWindow)
        let all = store.samples(from: from, to: dayEnd)
        let today = all.filter { $0.ts >= dayStart }
        let lastMin = all.filter { $0.ts >= nowTs - 60 }

        func iso(_ ts: Int?) -> String? { ts.map(CSVExporter.iso) }
        func r1(_ v: Double?) -> Double? { v.map { ($0 * 10).rounded() / 10 } }

        var lmClass: [String: Int] = [:]
        var lmDom: [String: Int] = [:]
        var lmEnergy = 0.0
        for s in lastMin {
            for c in s.classDB.keys { lmClass[c.rawValue, default: 0] += 1 }
            lmDom[s.dominant, default: 0] += 1
            lmEnergy += DB.toMeanSquare(s.overallDB)
        }

        let lastActivity = all.last(where: \.isActivity)?.ts
        let presence: Presence
        if all.filter({ $0.ts >= nowTs - Config.presenceWindow }).isEmpty {
            presence = Presence(estimate: "unknown", rule: "直近\(Config.presenceWindow / 60)分の記録が無い", minutes_since_activity: nil)
        } else if let la = lastActivity, nowTs - la <= Config.presenceWindow {
            presence = Presence(estimate: "present", rule: "直近\(Config.presenceWindow / 60)分以内に生活音あり",
                                minutes_since_activity: (nowTs - la) / 60)
        } else {
            presence = Presence(estimate: "absent", rule: "直近\(Config.presenceWindow / 60)分以内に生活音なし",
                                minutes_since_activity: lastActivity.map { (nowTs - $0) / 60 })
        }

        let counts = store.eventCounts(from: dayStart, to: dayEnd)
        let stats = DayAnalysis.summary(today, eventCounts: counts)
        var classSeconds: [String: Int] = [:]
        var dominantSeconds: [String: Int] = [:]
        for st in stats where st.item != "recorded" && st.item != "activity" {
            if st.item != "silence" { classSeconds[st.item] = st.seconds }
            dominantSeconds[st.item] = st.dominantSeconds ?? 0
        }
        let activity = stats.first { $0.item == "activity" }!

        let events = store.recentEvents(since: nowTs - 3600, limit: 5).map {
            Event(start: TimeFormat.iso.string(from: $0.start), end: TimeFormat.iso.string(from: $0.end),
                  class: $0.soundClass.rawValue, max_db: r1($0.maxDB)!)
        }

        return StateFile(
            schema_version: Config.schemaVersion,
            updated_at: TimeFormat.iso.string(from: now),
            monitoring: monitoring,
            status: status,
            input: input,
            ducking: ducking,
            class_map: classMapVersion,
            current: Current(
                as_of: current.map { TimeFormat.iso.string(from: $0.timestamp) },
                dominant_class: current?.dominantClass,
                overall_db: r1(current?.overallDB)
            ),
            last_minute: LastMinute(
                seconds: lastMin.count,
                avg_db: lastMin.isEmpty ? nil : r1(DB.fromMeanSquare(lmEnergy / Double(lastMin.count))),
                max_db: r1(lastMin.map(\.overallDB).max()),
                max_peak_db: r1(lastMin.map(\.peakDB).max()),
                dominant_class: lmDom.max { $0.value < $1.value }?.key,
                class_seconds: lmClass
            ),
            last_activity_at: iso(lastActivity),
            presence: presence,
            today: Today(
                date: day,
                recorded_seconds: today.count,
                activity_seconds: activity.seconds,
                first_activity_at: iso(activity.first),
                last_activity_at: iso(activity.last),
                class_seconds: classSeconds,
                dominant_seconds: dominantSeconds,
                events: counts
            ),
            recent_events: events
        )
    }

    func write(to url: URL = Config.stateURL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try enc.encode(self).write(to: url, options: .atomic)
    }
}
