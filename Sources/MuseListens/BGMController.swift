import Foundation
import AppKit
import SwiftUI
import OSLog

/// BGM プレイヤーとダッキングのまとめ役（Issue #8）。
/// キー（主トリガー）と声分類（副トリガー）を受けて、プレイヤーを下げたり戻したりする。
@MainActor
final class BGMController: ObservableObject {
    enum PlayerState: String { case notLoaded = "not_loaded", noMedia = "no_media", playing, paused, ducked }

    @Published private(set) var playerState: PlayerState = .notLoaded
    @Published private(set) var media = BGMPlayer.MediaState()
    @Published private(set) var keyPermission: KeyMonitor.Permission = KeyMonitor.permission
    @Published private(set) var message = ""
    @Published var settings: BGMSettings

    private let logger = Logger(subsystem: Config.subsystem, category: "BGM")
    private(set) var player: BGMPlayer?
    private var window: NSWindow?
    private var keyMonitor: KeyMonitor
    private var ducking = DuckingController()
    private var timer: Timer?
    private var busy = false
    private var pendingActions: [DuckingController.Action] = []
    /// ダッキングで止めた位置（再開に失敗した時の手がかり）
    private var duckedPosition: Double?
    private var duckCount = 0
    private var lastResumeAt: Date?
    private var lastResumeOK: Bool?

    init() {
        let s = BGMSettings.load()
        settings = s
        keyMonitor = KeyMonitor(key: TriggerKey.parse(s.trigger_key) ?? TriggerKey.parse("right_control")!)
        applySettings()
        keyMonitor.onChange = { [weak self] down in self?.key(down) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // 無ければ作る。あれば今の項目名で書き直す（古い項目は落ち、足りない項目は既定値で埋まる）
        try? s.save()
    }

    private func applySettings() {
        ducking.grace = settings.key_release_grace_seconds
        ducking.voiceHold = settings.voice_hold_seconds
        ducking.voiceStartsDuck = settings.voice_starts_duck
        ducking.voiceMinSeconds = max(1, settings.voice_min_seconds)
        if let k = TriggerKey.parse(settings.trigger_key) { keyMonitor.setKey(k) }
    }

    func saveSettings() {
        do { try settings.save() } catch { message = "設定を保存できません: \(error.localizedDescription)" }
        applySettings()
    }

    // MARK: 画面

    func showPlayer() {
        if player == nil {
            let p = BGMPlayer()
            p.onState = { [weak self] s in self?.media = s }
            player = p
            if !p.open(settings.page_url) { message = "このURLは開けません（NHK のページだけ開けます）" }
            startKeyMonitorIfPossible(prompt: true)
        }
        if window == nil, let player {
            let host = NSHostingView(rootView: BGMPlayerView(controller: self))
            let split = NSStackView(views: [host, player.webView])
            split.orientation = .vertical
            split.spacing = 0
            host.setContentHuggingPriority(.required, for: .vertical)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 820),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "MuseListens BGM"
            w.contentView = split
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func openPage() {
        saveSettings()
        guard let player else { showPlayer(); return }
        ducking.cancel()
        if !player.open(settings.page_url) { message = "このURLは開けません（NHK のページだけ開けます）" } else { message = "" }
    }

    func startFirstEpisode() {
        Task {
            guard let player else { return }
            if await !player.startEpisode(0) { message = "「このページで再生」が見つかりません" }
        }
    }

    func togglePlay() {
        Task {
            guard let player else { return }
            ducking.cancel()
            if media.paused { await player.play() } else { await player.pause() }
            await player.refresh()
        }
    }

    // MARK: 主トリガー（キー）

    func startKeyMonitorIfPossible(prompt: Bool) {
        keyPermission = KeyMonitor.permission
        if keyPermission == .notGranted && prompt { KeyMonitor.requestPermission() }
        keyPermission = KeyMonitor.permission
        if keyPermission == .granted { keyMonitor.start() }
    }

    private func key(_ down: Bool) {
        let now = Date()
        enqueue(down ? ducking.keyDown(now: now) : ducking.keyUp(now: now))
    }

    // MARK: 副トリガー（声分類）

    func handleSecond(_ r: SecondRecord) {
        guard player != nil else { return }
        let voice = DuckingController.isUserVoice(r, minDB: settings.voice_min_db)
        enqueue(ducking.second(isUserVoice: voice, at: r.timestamp, now: Date()))
    }

    // MARK: 実行

    private func tick() {
        if keyPermission == .notGranted, KeyMonitor.permission == .granted { startKeyMonitorIfPossible(prompt: false) }
        guard let player else { return }
        enqueue(ducking.tick(now: Date()))
        Task {
            let s = await player.refresh()
            // ダッキング中に本人がプレイヤーで再生を始めたら、ダッキングを取りやめる
            if ducking.ducked && s.found && !s.paused && !busy {
                logger.info("duck cancelled: playback resumed by user")
                ducking.cancel()
            }
            ducking.setPlayerPlaying(s.found && !s.paused)
            updatePlayerState()
        }
    }

    private func enqueue(_ actions: [DuckingController.Action]) {
        guard !actions.isEmpty else { return }
        pendingActions += actions
        runPending()
    }

    private func runPending() {
        guard !busy, !pendingActions.isEmpty, let player else { return }
        busy = true
        let a = pendingActions.removeFirst()
        Task {
            switch a {
            case .duck(let t):
                let pos = await player.duck(fadeSeconds: settings.fade_out_seconds)
                if let pos {
                    duckedPosition = pos
                    duckCount += 1
                    logger.info("duck start: trigger=\(t.rawValue, privacy: .public) position=\(pos, format: .fixed(precision: 1))")
                } else {
                    ducking.cancel()
                }
            case .resume:
                let ok = await resumeWithCheck(player)
                lastResumeAt = Date()
                lastResumeOK = ok
                logger.info("duck end: resumed=\(ok)")
            }
            await player.refresh()
            busy = false
            updatePlayerState()
            runPending()
        }
    }

    /// 再開して、再生位置が実際に進むかを確かめる。
    private func resumeWithCheck(_ player: BGMPlayer) async -> Bool {
        let from = duckedPosition ?? player.state.position
        guard await player.resume(fadeSeconds: settings.fade_in_seconds) else { return false }
        return await player.positionAdvances(from: from, within: 6)
    }

    private func updatePlayerState() {
        if player == nil { playerState = .notLoaded }
        else if ducking.ducked { playerState = .ducked }
        else if !media.found { playerState = .noMedia }
        else { playerState = media.paused ? .paused : .playing }
    }

    // MARK: state.json

    func stateForFile() -> StateFile.BGM {
        func iso(_ d: Date?) -> String? { d.map { TimeFormat.iso.string(from: $0) } }
        return StateFile.BGM(
            player: playerState.rawValue,
            episode: media.episode.isEmpty ? nil : media.episode,
            position_s: media.found ? (media.position * 10).rounded() / 10 : nil,
            page_url: player?.pageURL ?? settings.page_url,
            ducking: ducking.ducked,
            ducked_at: ducking.ducked ? iso(ducking.duckedAt) : nil,
            last_trigger: ducking.lastTrigger?.rawValue,
            resume_at: ducking.ducked ? iso(ducking.resumeAt) : nil,
            key_held: ducking.keyHeld,
            trigger_key: settings.trigger_key,
            key_permission: keyPermission.rawValue,
            key_permission_help: keyPermission == .granted ? nil :
                "システム設定 › プライバシーとセキュリティ › 入力監視 で MuseListens をオンにしてください（キーでのダッキングに必要）",
            voice_starts_duck: settings.voice_starts_duck,
            voice_cooldown_until: iso(ducking.voiceCooldownUntil.flatMap { $0 > Date() ? $0 : nil }),
            ducks_since_launch: duckCount,
            last_resume_at: iso(lastResumeAt),
            last_resume_ok: lastResumeOK
        )
    }
}

/// プレイヤー画面の上部（URL・操作・状態）。
struct BGMPlayerView: View {
    @ObservedObject var controller: BGMController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("NHK 聞き逃しの番組ページの URL", text: $controller.settings.page_url)
                    .textFieldStyle(.roundedBorder)
                Button("開く") { controller.openPage() }
                Button("最新の回を再生") { controller.startFirstEpisode() }
                Button(controller.media.paused ? "再生" : "一時停止") { controller.togglePlay() }
                    .disabled(!controller.media.found)
            }
            HStack(spacing: 12) {
                Text(stateText).font(.callout)
                if !controller.media.episode.isEmpty { Text(controller.media.episode).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text("キー: \(controller.settings.trigger_key)、離して \(String(format: "%g", controller.settings.key_release_grace_seconds)) 秒で再開、声だけでも下げる: \(controller.settings.voice_starts_duck ? "はい" : "いいえ")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if controller.keyPermission != .granted {
                HStack {
                    Text("キーでのダッキングには「入力監視」の許可が要ります（システム設定 › プライバシーとセキュリティ › 入力監視 で MuseListens をオン）。")
                        .font(.caption).foregroundStyle(.orange)
                    Button("設定を開く") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
                    }.font(.caption)
                }
            }
            if !controller.message.isEmpty { Text(controller.message).font(.caption).foregroundStyle(.red) }
        }
        .padding(10)
    }

    private var stateText: String {
        switch controller.playerState {
        case .notLoaded: return "未読み込み"
        case .noMedia: return "番組を選んで再生してください"
        case .playing: return "再生中 \(clock(controller.media.position))"
        case .paused: return "一時停止中 \(clock(controller.media.position))"
        case .ducked: return "ダッキング中（キーを離して話し終わったら戻ります）"
        }
    }

    private func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}
