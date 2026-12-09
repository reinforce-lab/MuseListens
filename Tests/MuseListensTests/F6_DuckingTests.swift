import Foundation
import Testing
@testable import MuseListens

/// F6: BGM ダッキング（Issue #8）
@Suite("F6 BGM ダッキング")
struct F6_DuckingTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    func playing() -> DuckingController {
        var d = DuckingController()
        d.setPlayerPlaying(true)
        return d
    }

    /// 1秒ごとに tick を回し、resume が出た時刻を返す。
    func resumeTime(_ d: inout DuckingController, from: Double, to: Double) -> Double? {
        var s = from
        while s <= to {
            if d.tick(now: at(s)).contains(.resume) { return s }
            s += 0.5
        }
        return nil
    }

    func voiceRecord(db: Double = 62, music: Double = 0.1, dominant: String = "voice") -> SecondRecord {
        SecondRecord(timestamp: t0, overallDB: db, peakDB: db + 10, classDB: [.voice: db], dominantClass: dominant,
                     confidence: 0.9, topLabel: "speech", topLabelConfidence: 0.9, crestDB: 5,
                     labels: [LabelScore(label: "speech", confidence: 0.9), LabelScore(label: "music", confidence: music)],
                     classMapVersion: "t")
    }

    @Test("F6.1 キーを押した瞬間に下げ、離して2秒後に戻す")
    func keyPressDucksAndResumesAfterGrace() {
        var d = playing()
        #expect(d.keyDown(now: at(0)) == [.duck(.key)])
        #expect(d.ducked)
        #expect(resumeTime(&d, from: 0, to: 30) == nil, "押している間は戻さない")
        #expect(d.keyUp(now: at(30)).isEmpty)
        #expect(resumeTime(&d, from: 30, to: 60) == 32)
        #expect(!d.ducked)
    }

    @Test("F6.1 猶予中に再び押すと猶予はリセットされ、最後に離した時から数える（猶予は設定で変えられる）")
    func repressResetsGrace() {
        var d = playing()
        d.grace = 10
        _ = d.keyDown(now: at(0)); _ = d.keyUp(now: at(3))
        #expect(resumeTime(&d, from: 3, to: 9) == nil)
        #expect(d.keyDown(now: at(9)).isEmpty, "ダッキング中の再押下は下げ直さない")
        _ = d.keyUp(now: at(12))
        #expect(resumeTime(&d, from: 12, to: 40) == 22)
    }

    @Test("F6.2 既定では声だけでは下げない（BGM の解説の声やタイピング音を声と取り違えるため）")
    func voiceAloneDoesNotDuckByDefault() {
        var d = playing()
        for s in 0..<60 { #expect(d.second(isUserVoice: true, at: at(Double(s)), now: at(Double(s))).isEmpty) }
        #expect(!d.ducked)
    }

    @Test("F6.2 キーを離したあとも話し続けている間は戻さず、声が止んでから2秒後に戻す")
    func voiceHoldsWhileDucked() {
        var d = playing()
        _ = d.keyDown(now: at(0)); _ = d.keyUp(now: at(5))
        for s in 6...12 { _ = d.second(isUserVoice: true, at: at(Double(s - 1)), now: at(Double(s))) }
        #expect(resumeTime(&d, from: 5, to: 30) == 14)
    }

    @Test("F6.1 再生していない時（本人が止めている時）は、キーを押しても何もしない")
    func noDuckWhenNotPlaying() {
        var d = DuckingController()
        #expect(d.keyDown(now: at(0)).isEmpty)
        _ = d.keyUp(now: at(1))
        #expect(resumeTime(&d, from: 1, to: 30) == nil)
    }

    @Test("F6.2 声だけでも下げる設定では、声が2秒続いたら下げ、声が止んでから2秒後に戻す（往復で上げ下げしない）")
    func voiceTrigger() {
        var d = playing()
        d.voiceStartsDuck = true
        #expect(d.second(isUserVoice: true, at: at(0), now: at(1)).isEmpty)
        #expect(d.second(isUserVoice: true, at: at(1), now: at(2)) == [.duck(.voice)])
        // 止めたあとも本人が話し続ける（会話の往復）
        for s in stride(from: 3.0, through: 20, by: 1) {
            let talking = Int(s) % 4 != 0  // 時々途切れる
            _ = d.second(isUserVoice: talking, at: at(s - 1), now: at(s))
            #expect(d.tick(now: at(s)).isEmpty, "\(s) 秒で戻ってしまった")
        }
        // 最後の声は 19 秒の時点（at 18）→ 21 秒に戻る
        #expect(resumeTime(&d, from: 20, to: 60) == 21)
    }

    @Test("F6.2 BGM（音楽が主体の秒）や小さい声では下がらない")
    func musicDoesNotTrigger() {
        #expect(DuckingController.isUserVoice(voiceRecord(), minDB: 50))
        #expect(!DuckingController.isUserVoice(voiceRecord(music: 0.8), minDB: 50), "音楽の確からしさが高い")
        #expect(!DuckingController.isUserVoice(voiceRecord(dominant: "other"), minDB: 50), "主体が声でない")
        #expect(!DuckingController.isUserVoice(voiceRecord(db: 45), minDB: 50), "声が小さい")
        var d = playing()
        d.voiceStartsDuck = true
        for s in 0..<30 {
            let r = voiceRecord(music: 0.85)
            #expect(d.second(isUserVoice: DuckingController.isUserVoice(r, minDB: 50), at: at(Double(s)), now: at(Double(s))).isEmpty)
        }
    }

    @Test("F6.2 声で下げたのに止めたとたん声が止んだら、BGM 自体の声とみなしてすぐ戻し、しばらく声では下げない")
    func radioSpeechIsNotUserVoice() {
        var d = playing()
        d.voiceStartsDuck = true
        d.voiceHold = 10
        _ = d.second(isUserVoice: true, at: at(0), now: at(1))
        #expect(d.second(isUserVoice: true, at: at(1), now: at(2)) == [.duck(.voice)])
        // 止めた後の秒には声が無い（分類の遅れで、止める前の秒が1つ来る）
        _ = d.second(isUserVoice: true, at: at(1.5), now: at(3))
        for s in 4...7 { _ = d.second(isUserVoice: false, at: at(Double(s - 1)), now: at(Double(s))) }
        let r = resumeTime(&d, from: 3, to: 12)
        #expect(r != nil && r! < 12, "声の猶予（10秒）を待たずに戻す: \(String(describing: r))")
        #expect(d.falseVoiceTriggers == 1)
        // 休みの間は、声が続いても下げない
        for s in 10...60 { #expect(d.second(isUserVoice: true, at: at(Double(s)), now: at(Double(s))).isEmpty) }
        // キーは効く
        #expect(d.keyDown(now: at(61)) == [.duck(.key)])
    }

    @Test("F6.3 キーで下げている間の声は、離した後の再開を後ろへずらす")
    func keyAndVoiceCombine() {
        var d = playing()
        _ = d.keyDown(now: at(0))
        _ = d.keyUp(now: at(5))
        _ = d.second(isUserVoice: true, at: at(6), now: at(7))
        #expect(resumeTime(&d, from: 6, to: 30) == 9)
    }

    @Test("F6.4 キーの読み替え: 右 Control は左右を区別し、オートリピートは無視する")
    func triggerKeyParsing() throws {
        let rc = try #require(TriggerKey.parse("right_control"))
        #expect(rc.interpret(.flagsChanged, keyCode: 62, flags: 0x0004_2001 | 0x2000) == true)
        #expect(rc.interpret(.flagsChanged, keyCode: 62, flags: 0x100) == false)
        #expect(rc.interpret(.flagsChanged, keyCode: 59, flags: 0x0004_0001) == nil, "左 Control は無関係")
        #expect(rc.interpret(.keyDown, keyCode: 62, flags: 0) == nil)
        let k = try #require(TriggerKey.parse("keycode:96"))
        #expect(k.interpret(.keyDown, keyCode: 96, flags: 0) == true)
        #expect(k.interpret(.keyDown, keyCode: 96, flags: 0, isRepeat: true) == nil)
        #expect(k.interpret(.keyUp, keyCode: 96, flags: 0) == false)
        #expect(TriggerKey.parse("hyper") == nil)
        #expect(TriggerKey.parse("fn") != nil)
    }

    @Test("F6.5 設定ファイル: 足りない項目は既定値、初期キーは右 Control、URL は貼り替えられる")
    func settingsFile() throws {
        let url = TestSupport.tempDir().appendingPathComponent("bgm.json")
        // 古い版の項目（grace_seconds / voice_trigger）は読まず、今の既定値になる
        try Data(#"{"page_url":"https://www.nhk.or.jp/radio/ondemand/detail.html?p=XXXX_01","grace_seconds":10,"voice_trigger":true,"voice_hold_seconds":4}"#.utf8).write(to: url)
        let s = BGMSettings.load(from: url)
        #expect(s.page_url.hasSuffix("p=XXXX_01"))
        #expect(s.key_release_grace_seconds == 2)
        #expect(s.voice_hold_seconds == 4)
        #expect(s.trigger_key == "right_control")
        #expect(!s.voice_starts_duck)
        try s.save(to: url)
        #expect(BGMSettings.load(from: url) == s)
        #expect(BGMSettings.load(from: url.appendingPathExtension("none")) == BGMSettings())
    }

    @Test("F6.6 プレイヤーが開くのは NHK のページだけ")
    func allowedHosts() {
        #expect(BGMSettings.isAllowedHost(URL(string: "https://www.nhk.or.jp/radio/ondemand/detail.html?p=a")))
        #expect(BGMSettings.isAllowedHost(URL(string: "https://vod-stream.nhk.jp/x/index.m3u8")))
        #expect(!BGMSettings.isAllowedHost(URL(string: "https://example.com/")))
        #expect(!BGMSettings.isAllowedHost(URL(string: "https://nhk.or.jp.example.com/")))
        #expect(!BGMSettings.isAllowedHost(URL(string: "http://www.nhk.or.jp/")))
    }

    @Test("F6.7 state.json に bgm 欄（プレイヤーの状態・ダッキング中か・最後のトリガー・許可）が出る")
    func stateFileHasBGM() throws {
        let dir = TestSupport.tempDir()
        let store = try Store(url: dir.appendingPathComponent("db.sqlite"))
        let bgm = StateFile.BGM(player: "ducked", episode: "クラシックの庭", position_s: 110.1, page_url: "https://www.nhk.or.jp/x",
                                ducking: true, ducked_at: "2026-12-09T18:00:00+09:00", last_trigger: "key",
                                resume_at: nil, key_held: true, trigger_key: "right_control", key_permission: "not_granted",
                                key_permission_help: "入力監視", voice_starts_duck: false, voice_cooldown_until: nil,
                                ducks_since_launch: 1, last_resume_at: nil, last_resume_ok: nil)
        let url = dir.appendingPathComponent("state.json")
        try StateFile.build(now: Date(), store: store, monitoring: true, status: "x", current: nil, bgm: bgm).write(to: url)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let b = try #require(json["bgm"] as? [String: Any])
        #expect(b["player"] as? String == "ducked")
        #expect(b["ducking"] as? Bool == true)
        #expect(b["last_trigger"] as? String == "key")
        #expect(b["key_permission"] as? String == "not_granted")
    }
}
