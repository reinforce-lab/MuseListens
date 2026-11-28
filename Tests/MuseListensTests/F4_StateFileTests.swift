import Foundation
import Testing
@testable import MuseListens

/// F4: Museが「今の状態」を読める口（状態ファイル）
@Suite("F4 状態ファイル")
struct F4_StateFileTests {

    /// now から見て `minutesAgo` 分前から `count` 秒ぶん、声の記録を入れた Store。
    func store(voiceMinutesAgo: Int?, now: Date, ambientMinutes: Int = 0) throws -> Store {
        let store = try Store(url: TestSupport.tempDir().appendingPathComponent("db.sqlite"))
        let base = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        // 静かな環境音（生活音ではない）を直近 ambientMinutes 分
        for s in stride(from: ambientMinutes * 60, to: 0, by: -1) {
            store.append(TestSupport.record(-s, overall: 42, classDB: [.other: 42], dominant: "other", base: base))
        }
        if let m = voiceMinutesAgo {
            for s in 0..<5 {
                store.append(TestSupport.record(-m * 60 + s, overall: 62, classDB: [.voice: 62], dominant: "voice", base: base))
            }
        }
        store.flush()
        return store
    }

    func json(_ st: StateFile) throws -> [String: Any] {
        let url = TestSupport.tempDir().appendingPathComponent("state.json")
        try st.write(to: url)
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    @Test("F4.1 必要な項目がそろっている（鮮度・現在・直近1分・最後の生活音・在室推定・今日の集計）")
    func hasRequiredKeys() throws {
        let now = Date()
        let st = StateFile.build(now: now, store: try store(voiceMinutesAgo: 0, now: now), monitoring: true, status: "test", current: nil)
        let obj = try json(st)
        for key in ["updated_at", "current", "last_minute", "last_activity_at", "presence", "today", "schema_version", "class_map"] {
            #expect(obj[key] != nil, "\(key) が無い")
        }
        let lm = obj["last_minute"] as! [String: Any]
        for key in ["avg_db", "max_db", "dominant_class", "class_seconds"] { #expect(lm[key] != nil, "last_minute.\(key) が無い") }
        let today = obj["today"] as! [String: Any]
        #expect((today["class_seconds"] as? [String: Int])?["voice"] == 5)
    }

    @Test("F4.1 updated_at は書いた時刻（ISO 8601、オフセット付き）")
    func updatedAtIsISO() throws {
        let now = Date()
        let st = StateFile.build(now: now, store: try store(voiceMinutesAgo: nil, now: now), monitoring: true, status: "", current: nil)
        #expect(st.updated_at.wholeMatch(of: #/\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(Z|[+-]\d\d:\d\d)/#) != nil)
        #expect(abs(TimeFormat.iso.date(from: st.updated_at)!.timeIntervalSince(now)) < 1)
    }

    @Test("F4.2 直近10分以内に生活音があれば在室（present）")
    func presentWhenRecentActivity() throws {
        let now = Date()
        let st = StateFile.build(now: now, store: try store(voiceMinutesAgo: 3, now: now, ambientMinutes: 12), monitoring: true, status: "", current: nil)
        #expect(st.presence.estimate == "present")
        #expect(st.presence.minutes_since_activity == 2 || st.presence.minutes_since_activity == 3)
    }

    @Test("F4.2 記録はあるが生活音が10分以上ない（空調などの環境音だけ）なら不在（absent）")
    func absentWhenOnlyAmbient() throws {
        let now = Date()
        let st = StateFile.build(now: now, store: try store(voiceMinutesAgo: nil, now: now, ambientMinutes: 12), monitoring: true, status: "", current: nil)
        #expect(st.presence.estimate == "absent")
        #expect(st.last_activity_at == nil)
    }

    @Test("F4.2 直近の記録自体が無ければ unknown（アプリ停止・スリープ）")
    func unknownWithoutRecords() throws {
        let now = Date()
        let st = StateFile.build(now: now, store: try store(voiceMinutesAgo: nil, now: now), monitoring: false, status: "", current: nil)
        #expect(st.presence.estimate == "unknown")
    }

    @Test("F4.3 状態ファイルは数KBに収まる")
    func isSmall() throws {
        let now = Date()
        let url = TestSupport.tempDir().appendingPathComponent("state.json")
        try StateFile.build(now: now, store: try store(voiceMinutesAgo: 1, now: now, ambientMinutes: 30), monitoring: true, status: "", current: nil).write(to: url)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! Int
        #expect(size < 8 * 1024)
    }
}
