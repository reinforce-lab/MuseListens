import Foundation
import Testing
import CoreAudio
@testable import MuseListens

/// F5: 入力デバイスを見失っても、戻ったら自動で監視を再開する（Issue #7）
@Suite("F5 入力デバイスの消失と復帰")
struct F5_InputRecoveryTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let mic = DeviceSnapshot(uid: "mic-1", name: "Studio Display のマイク", usable: true, lastUsedListed: true)
    let gone = DeviceSnapshot(uid: nil, name: nil, usable: false, lastUsedListed: false)
    let listedButNotDefault = DeviceSnapshot(uid: nil, name: nil, usable: false, lastUsedListed: true)

    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    /// 起動して音声が届き、running になった状態を作る。
    func running() -> InputRecovery {
        var r = InputRecovery()
        r.requestStart(snapshot: mic, now: at(0))
        #expect(r.tick(now: at(0)) == [.start])
        r.startSucceeded(now: at(0))
        r.audioArrived(at: at(0.1))
        #expect(r.phase == .running)
        return r
    }

    /// 1秒ごとに tick を回し、出た指示を時刻つきで集める。
    func run(_ r: inout InputRecovery, from: Double, to: Double, audio: Bool = true) -> [(Double, InputRecovery.Action)] {
        var out: [(Double, InputRecovery.Action)] = []
        var s = from
        while s <= to {
            if audio, r.phase == .running { r.audioArrived(at: at(s)) }
            for a in r.tick(now: at(s)) { out.append((s, a)) }
            s += 1
        }
        return out
    }

    @Test("F5.1 デバイスが消えたら止め、戻ったら（反転した時に）自動で開き直す")
    func reopensWhenDeviceReturns() {
        var r = running()
        #expect(r.devicesChanged(gone, now: at(100)) == [.stop])
        #expect(r.isLost)
        #expect(run(&r, from: 101, to: 3600).isEmpty, "デバイスが無い間は試さない")

        #expect(r.devicesChanged(mic, now: at(3601)).isEmpty)
        #expect(r.tick(now: at(3602)) == [], "合体のため少し待つ")
        #expect(r.tick(now: at(3603)) == [.start])
        r.startSucceeded(now: at(3603))
        r.audioArrived(at: at(3603.5))
        #expect(r.tick(now: at(3604)) == [])
        #expect(r.phase == .running)
        #expect(!r.isLost)
        #expect(r.diagnostics.recoveredAt == at(3603.5))
        #expect(r.diagnostics.lostAt == at(100))
    }

    @Test("F5.2 通知が連射されても、開き直しは1回にまとめる")
    func coalescesBurst() {
        var r = running()
        _ = r.devicesChanged(gone, now: at(10))
        // 戻る途中で通知が10回来る（消えたり現れたり）
        for i in 0..<10 {
            _ = r.devicesChanged(i % 2 == 0 ? mic : gone, now: at(20 + Double(i) * 0.1))
        }
        _ = r.devicesChanged(mic, now: at(21))
        let starts = run(&r, from: 21, to: 40, audio: false).filter { $0.1 == .start }
        #expect(starts.count == 1)
    }

    @Test("F5.2 使える／使えないが変わらない通知では、何もしない")
    func ignoresUnrelatedNotifications() {
        var r = running()
        for i in 0..<20 { #expect(r.devicesChanged(mic, now: at(Double(i))).isEmpty) }
        #expect(run(&r, from: 1, to: 60).isEmpty)
        #expect(r.diagnostics.attempts == 1)
    }

    @Test("F5.3 開けない状態が続くと、30秒・1分・2分…最大10分の間隔を空けて静かに再試行する")
    func backsOff() {
        var r = InputRecovery()
        r.requestStart(snapshot: mic, now: at(0))
        var attempts: [Double] = []
        var s = 0.0
        while s <= 3600 {
            for a in r.tick(now: at(s)) where a == .start {
                attempts.append(s)
                r.startFailed("開けません", now: at(s))
            }
            s += 1
        }
        let gaps = zip(attempts, attempts.dropFirst()).map { $1 - $0 }
        #expect(Array(gaps.prefix(6)) == [30, 60, 120, 240, 480, 600])
        #expect(gaps.allSatisfy { $0 <= 600 })
        #expect(attempts.count < 12, "1時間で \(attempts.count) 回（連打していない）")
        #expect(r.diagnostics.lostReason == .failedToStart)
        #expect(r.diagnostics.consecutiveFailures == attempts.count)
    }

    @Test("F5.4 復帰の成功は「開けた」ではなく「音声が届いた」で判定する")
    func successRequiresAudio() {
        var r = running()
        _ = r.devicesChanged(gone, now: at(10))
        _ = r.devicesChanged(mic, now: at(20))
        #expect(r.tick(now: at(22)) == [.start])
        r.startSucceeded(now: at(22))
        // 開けたが音が来ない（死んだストリーム）
        #expect(run(&r, from: 23, to: 26, audio: false).isEmpty)
        #expect(r.tick(now: at(27)) == [.stop])
        #expect(r.isLost)
        #expect(r.diagnostics.lastError?.contains("音声が届きません") == true)
        #expect(r.diagnostics.consecutiveFailures == 1)
        // デバイスは一覧に見えているので、間隔を空けて再試行する
        #expect(r.nextAttemptAt == at(27 + 30))
    }

    @Test("F5.4 動作中に音声が途絶えたら、見失ったとして記録し、間隔を空けて開き直す")
    func stallIsDetected() {
        var r = running()
        _ = run(&r, from: 1, to: 50)
        let acts = run(&r, from: 51, to: 70, audio: false)
        #expect(acts.first?.1 == .stop)
        #expect(r.diagnostics.lostReason == .noAudio)
        #expect(r.diagnostics.listedAtLoss == true)
        #expect(r.nextAttemptAt != nil)
    }

    @Test("F5.5 見失った時刻・理由・その時点で一覧にあったかを記録する")
    func recordsLossDiagnostics() {
        var r = running()
        _ = r.devicesChanged(listedButNotDefault, now: at(42))
        #expect(r.diagnostics.lostAt == at(42))
        #expect(r.diagnostics.lostReason == .notListed)
        #expect(r.diagnostics.listedAtLoss == true)

        var r2 = running()
        _ = r2.devicesChanged(gone, now: at(42))
        #expect(r2.diagnostics.listedAtLoss == false)
    }

    @Test("F5.5 既定の入力が別のデバイスに替わったら、まとめて1回開き直す（見失いではない）")
    func defaultDeviceSwitch() {
        var r = running()
        let other = DeviceSnapshot(uid: "mic-2", name: "USB マイク", usable: true, lastUsedListed: true)
        #expect(r.devicesChanged(other, now: at(10)) == [.stop])
        #expect(!r.isLost)
        #expect(run(&r, from: 10, to: 20, audio: false).filter { $0.1 == .start }.count == 1)
    }

    @Test("F5.6 消えたデバイスの UID を引いて kAudioObjectUnknown が返ったら「無い」として扱う")
    func unknownObjectIsNotSuccess() {
        // エラーは返らないが、ID は kAudioObjectUnknown（Mumble で問題になった落とし穴）
        #expect(AudioDevices.device(forUID: "gone") { _ in (noErr, AudioObjectID(kAudioObjectUnknown)) } == nil)
        #expect(AudioDevices.device(forUID: "err") { _ in (OSStatus(kAudioHardwareBadObjectError), 42) } == nil)
        #expect(AudioDevices.device(forUID: "ok") { _ in (noErr, 42) } == 42)
        #expect(AudioDevices.validID(status: noErr, id: AudioObjectID(kAudioObjectUnknown)) == nil)
    }

    @Test("F5.6 実機の CoreAudio: 存在しない UID は nil、今の見え方を例外なく取れる")
    func realCoreAudioLookups() {
        #expect(AudioDevices.device(forUID: "MuseListens-test-no-such-device") == nil)
        let snap = AudioDevices.snapshot(lastUsedUID: "MuseListens-test-no-such-device")
        #expect(snap.lastUsedListed == false)
        if snap.usable { #expect(snap.uid != nil) }
    }

    @Test("F5.7 state.json に input 欄（状態・見失った時刻と理由・一覧にあったか・試行）が出る")
    func stateFileHasInput() throws {
        let dir = TestSupport.tempDir()
        let store = try Store(url: dir.appendingPathComponent("db.sqlite"))
        let input = StateFile.Input(state: "lost", device: "Studio Display のマイク", device_usable: true,
                                    lost_at: "2026-11-29T13:04:10+09:00", lost_reason: "no_audio", listed_at_loss: true,
                                    recovered_at: nil, attempts: 3, consecutive_failures: 2,
                                    last_attempt_at: nil, next_attempt_at: "2026-11-29T13:06:10+09:00", last_error: "x")
        let url = dir.appendingPathComponent("state.json")
        try StateFile.build(now: Date(), store: store, monitoring: false, status: "入力デバイスを見失いました",
                            current: nil, input: input).write(to: url)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let i = try #require(json["input"] as? [String: Any])
        #expect(i["state"] as? String == "lost")
        #expect(i["lost_reason"] as? String == "no_audio")
        #expect(i["listed_at_loss"] as? Bool == true)
        #expect(i["attempts"] as? Int == 3)
        #expect(json["monitoring"] as? Bool == false)
    }
}
