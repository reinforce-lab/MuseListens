import Foundation
import Testing
@testable import MuseListens

/// F6: 音声入力のキーで、システムの出力音量を下げる（#8 → #10）
@Suite("F6 ダッキング（システムの出力音量）")
struct F6_DuckingTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    /// 0.5秒ごとに tick を回し、resume が出た時刻を返す。
    func resumeTime(_ d: inout DuckingController, from: Double, to: Double) -> Double? {
        var s = from
        while s <= to {
            if d.tick(now: at(s)).contains(.resume) { return s }
            s += 0.5
        }
        return nil
    }

    @Test("F6.1 キーを押した瞬間に下げ、押している間は下げたまま、離して2秒後に戻す")
    func keyPressDucksAndResumesAfterGrace() {
        var d = DuckingController()
        #expect(d.keyDown(now: at(0)) == [.duck])
        #expect(d.ducked)
        #expect(resumeTime(&d, from: 0, to: 30) == nil, "押している間は戻さない")
        #expect(d.keyUp(now: at(30)).isEmpty)
        #expect(resumeTime(&d, from: 30, to: 60) == 32)
        #expect(!d.ducked)
    }

    @Test("F6.1 待っている間にまた押したら待ちはリセットされ、最後に離した時から数える")
    func repressResetsGrace() {
        var d = DuckingController()
        _ = d.keyDown(now: at(0)); _ = d.keyUp(now: at(3))
        #expect(d.tick(now: at(4)).isEmpty)
        #expect(d.keyDown(now: at(4)).isEmpty, "下げている最中の再押下は下げ直さない")
        #expect(resumeTime(&d, from: 4, to: 10) == nil)
        _ = d.keyUp(now: at(10))
        #expect(resumeTime(&d, from: 10, to: 30) == 12)
    }

    @Test("F6.1 待ち時間は設定で変えられる（0 なら離してすぐ戻す）")
    func graceIsConfigurable() {
        var d = DuckingController()
        d.grace = 0
        _ = d.keyDown(now: at(0)); _ = d.keyUp(now: at(1))
        #expect(d.tick(now: at(1)) == [.resume])
    }

    @Test("F6.2 下げている最中に本人が音量を触ったら、取りやめて戻さない")
    func cancelDoesNotResume() {
        var d = DuckingController()
        _ = d.keyDown(now: at(0))
        d.cancel()
        _ = d.keyUp(now: at(1))
        #expect(resumeTime(&d, from: 1, to: 30) == nil)
        #expect(OutputVolume.userAdjusted(current: 0.5, expected: 0.1))
        #expect(!OutputVolume.userAdjusted(current: 0.101, expected: 0.1), "読み直しの小さな丸め誤差は本人の操作とみなさない")
    }

    @Test("F6.2 出力の音量を変えられない時は下げない")
    func disabledDoesNotDuck() {
        var d = DuckingController()
        d.setEnabled(false)
        #expect(d.keyDown(now: at(0)).isEmpty)
        #expect(!d.ducked)
    }

    @Test("F6.3 フェードは細かい刻みで直線的に動き、最後は目標の値になる")
    func rampIsLinearAndSmooth() {
        let r = OutputVolume.ramp(from: 0.5, to: 0.1, duration: 0.4, interval: 0.03)
        #expect(r.count == 13)
        #expect(abs(r.last! - 0.1) < 1e-9)
        let steps = zip([0.5] + r, r).map { $1 - $0 }
        #expect(steps.allSatisfy { abs($0 - steps[0]) < 1e-9 }, "刻みが一定（直線）")
        #expect(steps.allSatisfy { abs($0) <= 0.035 }, "1段の変化が小さい（ガクッと変わらない）")
        let up = OutputVolume.ramp(from: 0.1, to: 0.5, duration: 1.5, interval: 0.03)
        #expect(up.count == 50 && abs(up.last! - 0.5) < 1e-9)
        #expect(OutputVolume.ramp(from: 0.3, to: 0.6, duration: 0) == [0.6])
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

    @Test("F6.5 設定ファイル: 既定値、足りない項目の補完、#8 の bgm.json からの引き継ぎ")
    func settingsFile() throws {
        let dir = TestSupport.tempDir()
        let url = dir.appendingPathComponent("ducking.json")
        let legacy = dir.appendingPathComponent("bgm.json")
        let d = DuckingSettings()
        #expect(d.trigger_key == "right_control" && d.key_release_grace_seconds == 2 && d.duck_level == 0.2)
        // ducking.json が無ければ bgm.json のキー設定を引き継ぐ（知らない項目は無視）
        try Data(#"{"page_url":"https://www.nhk.or.jp/x","trigger_key":"right_option","voice_starts_duck":false}"#.utf8).write(to: legacy)
        var s = DuckingSettings.load(from: url, legacy: legacy)
        #expect(s.trigger_key == "right_option")
        #expect(s.fade_in_seconds == 1.5)
        try s.save(to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("page_url") && !text.contains("voice"), "古い項目は書き戻さない")
        // ducking.json があればそちらが優先。範囲外の値は丸める
        try Data(#"{"duck_level":3,"key_release_grace_seconds":0.5}"#.utf8).write(to: url)
        s = DuckingSettings.load(from: url, legacy: legacy)
        #expect(s.duck_level == 1 && s.key_release_grace_seconds == 0.5 && s.trigger_key == "right_control")
    }

    @Test("F6.6 下げたまま終わっていたら、次の起動で戻す（本人が触っていた・デバイスが違う時は戻さない）")
    func restoreRecord() throws {
        let url = TestSupport.tempDir().appendingPathComponent("ducking-restore.json")
        let r = DuckingRestoreRecord(active: true, device_uid: "out-1", original_volume: 0.5, ducked_volume: 0.1, at: "x")
        r.save(to: url)
        let loaded = try #require(DuckingRestoreRecord.load(from: url))
        #expect(loaded == r)
        #expect(loaded.shouldRestore(currentUID: "out-1", currentVolume: 0.1))
        #expect(!loaded.shouldRestore(currentUID: "out-1", currentVolume: 0.4), "本人が音量を変えていた")
        #expect(!loaded.shouldRestore(currentUID: "out-2", currentVolume: 0.1), "別のデバイス")
        var done = r; done.active = false
        #expect(!done.shouldRestore(currentUID: "out-1", currentVolume: 0.1), "きちんと戻して終わっていた")
    }

    @Test("F6.7 state.json に ducking 欄（状態・キー・入力監視の許可・元の音量）が出る")
    func stateFileHasDucking() throws {
        let dir = TestSupport.tempDir()
        let store = try Store(url: dir.appendingPathComponent("db.sqlite"))
        let du = StateFile.Ducking(state: "ducked", key_held: true, trigger_key: "right_control", key_permission: "not_granted",
                                   key_permission_help: "入力監視", output_device: "Studio Displayのスピーカー", output_volume: 0.062,
                                   volume_controllable: true, original_volume: 0.31, ducked_volume: 0.062,
                                   ducked_at: "2026-12-09T19:00:00+09:00", resume_at: nil, ducks_since_launch: 1,
                                   last_resume_at: nil, last_restore: nil)
        let url = dir.appendingPathComponent("state.json")
        try StateFile.build(now: Date(), store: store, monitoring: true, status: "x", current: nil, ducking: du).write(to: url)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let b = try #require(json["ducking"] as? [String: Any])
        #expect(b["state"] as? String == "ducked")
        #expect(b["key_permission"] as? String == "not_granted")
        #expect(b["original_volume"] as? Double == 0.31)
        #expect(json["bgm"] == nil)
    }
}
