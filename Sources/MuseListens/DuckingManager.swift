import Foundation
import AppKit
import CoreAudio
import OSLog

/// 音声入力のキーを押している間（と離して少しの間）、システムの出力音量を下げる（#10）。
/// 何を再生していても効く。声やマイク入力では判断しない。
@MainActor
final class DuckingManager: ObservableObject {
    enum Phase: String { case idle, fadingOut = "fading_out", ducked, fadingIn = "fading_in" }
    /// 最後に戻した時の結果
    enum RestoreResult: String { case restored, userAdjusted = "user_adjusted", deviceChanged = "device_changed", recoveredAtLaunch = "recovered_at_launch" }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var keyPermission: KeyMonitor.Permission = KeyMonitor.permission
    @Published private(set) var message = ""
    private(set) var settings: DuckingSettings

    private let logger = Logger(subsystem: Config.subsystem, category: "Ducking")
    private var keyMonitor: KeyMonitor
    private var ducking = DuckingController()
    private var tickTimer: Timer?
    private var fadeTimer: Timer?

    // 下げている間の記録
    private var device: AudioObjectID?
    private var deviceUID: String?
    private var originalVolume: Double?
    private var duckedVolume: Double?
    /// こちらが最後に書いて読み直した値（本人が触ったかの判定用）
    private var expectedVolume: Double?
    private var duckCount = 0
    private var lastResumeAt: Date?
    private var lastRestore: RestoreResult?

    init() {
        let s = DuckingSettings.load()
        settings = s
        try? s.save()  // 無ければ作る。あれば今の項目名で書き直す
        keyMonitor = KeyMonitor(key: TriggerKey.parse(s.trigger_key) ?? TriggerKey.parse("right_control")!)
        ducking.grace = s.key_release_grace_seconds
        keyMonitor.onChange = { [weak self] down in self?.key(down) }
        recoverFromCrash()
        startKeyMonitor(prompt: true)
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: キー

    func startKeyMonitor(prompt: Bool) {
        keyPermission = KeyMonitor.permission
        if keyPermission == .notGranted && prompt { KeyMonitor.requestPermission() }
        keyPermission = KeyMonitor.permission
        if keyPermission == .granted { keyMonitor.start() }
    }

    func openPermissionSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }

    private func key(_ down: Bool) {
        let now = Date()
        perform(down ? ducking.keyDown(now: now) : ducking.keyUp(now: now))
    }

    private func tick() {
        if keyPermission == .notGranted, KeyMonitor.permission == .granted { startKeyMonitor(prompt: false) }
        perform(ducking.tick(now: Date()))
    }

    private func perform(_ actions: [DuckingController.Action]) {
        for a in actions {
            switch a {
            case .duck: duck()
            case .resume: resume()
            }
        }
    }

    // MARK: 下げる・戻す

    private func duck() {
        // 戻している途中で押し直した時は、覚えている元の音量のまま、今の値から下げ直す
        let restoring = phase == .fadingIn && originalVolume != nil && device != nil
        stopFade()
        if !restoring {
            guard let id = OutputVolume.defaultOutputDevice(), OutputVolume.isSettable(id), let v = OutputVolume.get(id) else {
                message = "出力の音量を変えられないデバイスです（下げられません）"
                ducking.cancel()
                return
            }
            device = id
            deviceUID = AudioDevices.uid(of: id)
            originalVolume = v
        }
        guard let id = device, let original = originalVolume, let current = OutputVolume.get(id) else { ducking.cancel(); return }
        let target = original * settings.duck_level
        duckedVolume = target
        message = ""
        duckCount += 1
        DuckingRestoreRecord(active: true, device_uid: deviceUID, original_volume: original, ducked_volume: target,
                             at: TimeFormat.iso.string(from: Date())).save()
        logger.info("duck start: \(original, format: .fixed(precision: 3)) -> \(target, format: .fixed(precision: 3))")
        phase = .fadingOut
        fade(id, from: current, to: target, duration: settings.fade_out_seconds) { [weak self] in self?.phase = .ducked }
    }

    private func resume() {
        guard let id = device, let original = originalVolume else { finish(.restored); return }
        stopFade()
        // デバイスが替わった・消えた時は、元のデバイスには触らない
        guard OutputVolume.defaultOutputDevice() == id, let current = OutputVolume.get(id) else {
            logger.info("duck end: output device changed, not restoring")
            finish(.deviceChanged)
            return
        }
        // 下げている間に本人が音量を変えたら、その値を尊重して戻さない
        if let e = expectedVolume, OutputVolume.userAdjusted(current: current, expected: e) {
            logger.info("duck end: user adjusted volume, not restoring")
            finish(.userAdjusted)
            return
        }
        phase = .fadingIn
        fade(id, from: current, to: original, duration: settings.fade_in_seconds) { [weak self] in
            self?.logger.info("duck end: restored \(original, format: .fixed(precision: 3))")
            self?.finish(.restored)
        }
    }

    private func finish(_ r: RestoreResult) {
        lastRestore = r
        lastResumeAt = Date()
        phase = .idle
        DuckingRestoreRecord(active: false, device_uid: deviceUID, original_volume: originalVolume ?? 0,
                             ducked_volume: duckedVolume ?? 0, at: TimeFormat.iso.string(from: Date())).save()
        device = nil; deviceUID = nil; originalVolume = nil; duckedVolume = nil; expectedVolume = nil
    }

    private func fade(_ id: AudioObjectID, from: Double, to: Double, duration: TimeInterval, done: @escaping () -> Void) {
        var steps = OutputVolume.ramp(from: from, to: to, duration: duration)
        expectedVolume = OutputVolume.get(id)
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                // フェードの途中で本人が音量を触ったら、そこでやめる
                if let e = self.expectedVolume, let cur = OutputVolume.get(id), OutputVolume.userAdjusted(current: cur, expected: e) {
                    t.invalidate(); self.fadeTimer = nil
                    self.logger.info("fade stopped: user adjusted volume")
                    self.ducking.cancel()
                    self.finish(.userAdjusted)
                    return
                }
                guard !steps.isEmpty else { t.invalidate(); self.fadeTimer = nil; done(); return }
                OutputVolume.set(id, steps.removeFirst())
                self.expectedVolume = OutputVolume.get(id)
            }
        }
    }

    private func stopFade() {
        fadeTimer?.invalidate()
        fadeTimer = nil
    }

    /// 下げたままアプリが終わっていたら、起動時に元の音量へ戻す。
    private func recoverFromCrash() {
        guard let r = DuckingRestoreRecord.load(), r.active else { return }
        guard let id = OutputVolume.defaultOutputDevice(), let cur = OutputVolume.get(id) else { return }
        if r.shouldRestore(currentUID: AudioDevices.uid(of: id), currentVolume: cur) {
            OutputVolume.set(id, r.original_volume)
            logger.info("restored volume left ducked by previous run")
            lastRestore = .recoveredAtLaunch
            lastResumeAt = Date()
        }
        var done = r; done.active = false; done.save()
    }

    /// 終了時: 下げていれば元に戻す。
    func shutdown() {
        stopFade()
        if phase != .idle, let id = device, let original = originalVolume, OutputVolume.defaultOutputDevice() == id {
            if let e = expectedVolume, let cur = OutputVolume.get(id), OutputVolume.userAdjusted(current: cur, expected: e) {
                finish(.userAdjusted)
            } else {
                OutputVolume.set(id, original)
                finish(.restored)
            }
        }
    }

    // MARK: state.json

    func stateForFile() -> StateFile.Ducking {
        func iso(_ d: Date?) -> String? { d.map { TimeFormat.iso.string(from: $0) } }
        func r3(_ v: Double?) -> Double? { v.map { ($0 * 1000).rounded() / 1000 } }
        let out = OutputVolume.defaultOutputDevice()
        return StateFile.Ducking(
            state: phase.rawValue,
            key_held: ducking.keyHeld,
            trigger_key: settings.trigger_key,
            key_permission: keyPermission.rawValue,
            key_permission_help: keyPermission == .granted ? nil :
                "システム設定 › プライバシーとセキュリティ › 入力監視 で MuseListens をオンにしてください（キーで音量を下げるのに必要）",
            output_device: out.flatMap(AudioDevices.name(of:)),
            output_volume: r3(out.flatMap(OutputVolume.get)),
            volume_controllable: out.map(OutputVolume.isSettable) ?? false,
            original_volume: r3(originalVolume),
            ducked_volume: r3(duckedVolume),
            ducked_at: phase == .idle ? nil : iso(ducking.duckedAt),
            resume_at: iso(ducking.resumeAt),
            ducks_since_launch: duckCount,
            last_resume_at: iso(lastResumeAt),
            last_restore: lastRestore?.rawValue
        )
    }

    var statusText: String {
        if keyPermission != .granted { return "入力監視が未許可（キーで音量を下げられません）" }
        switch phase {
        case .idle: return message.isEmpty ? "\(settings.trigger_key) で音量を下げます" : message
        case .fadingOut, .ducked: return "音量を下げています"
        case .fadingIn: return "音量を戻しています"
        }
    }
}
