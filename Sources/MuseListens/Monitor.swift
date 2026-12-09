import Foundation
import AVFoundation
import ServiceManagement
import OSLog

/// 常駐の監視本体。マイク → パイプライン → 保存・イベント → 画面表示。
@MainActor
final class Monitor: ObservableObject {
    @Published private(set) var current: SecondRecord?
    @Published private(set) var recentEvents: [SoundEvent] = []
    @Published private(set) var statusMessage: String = "起動中…"
    @Published private(set) var isRunning = false
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet { setLaunchAtLogin(launchAtLogin) }
    }

    private let logger = Logger(subsystem: Config.subsystem, category: "Monitor")
    /// BGM ダッキング（副トリガーへ1秒レコードを渡し、state.json に状態を出す）
    weak var bgm: BGMController?
    /// 開き直すたびに作り直す（見失ったデバイスを握ったままのエンジンを使い回さない）
    private var engine: AVAudioEngine?
    private var recovery = InputRecovery()
    private let bufferClock = BufferClock()
    private var recoveryTimer: Timer?
    private var stopObservingDevices: (() -> Void)?
    /// 最後に音声が取れたデバイスの UID（見失った時に、一覧にまだあるかを調べるため）
    private var lastUsedUID: String?
    private var lastUsedName: String?
    private var sampleRate: Double = 0
    private let audioQueue = DispatchQueue(label: "muselistens.audio", qos: .utility)
    private var pipeline: SoundPipeline?
    private let detector = EventDetector()
    private var store: Store?
    private var configObserver: NSObjectProtocol?
    private var housekeeping: Timer?
    private var stateTimer: Timer?
    private let stateQueue = DispatchQueue(label: "muselistens.state", qos: .utility)
    private var lastExportCheckDay = ""

    init() {
        ClassMap.shared.loadOrInstall()
        do { store = try Store() } catch {
            statusMessage = "DBを開けません: \(error.localizedDescription)"
        }
        if let store {
            recentEvents = store.recentEvents(since: Int(Date().timeIntervalSince1970) - 6 * 3600)
        }
        stopObservingDevices = AudioDevices.observeChanges(queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.devicesChanged(source: "CoreAudio の通知") }
        }
        recoveryTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.recoveryTick() }
        }
        housekeeping = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.dailyExportIfNeeded() }
        }
        stateTimer = Timer.scheduledTimer(withTimeInterval: Config.stateInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.minuteTick() }
        }
        Task { await start() }
    }

    /// 1分ごと: 対応表の読み直し確認と、状態ファイルの更新。
    private func minuteTick() {
        ClassMap.shared.reloadIfChanged()
        // 通知を取りこぼしても、1分ごとの再スキャンで反転に気づけるように
        devicesChanged(source: "定期の再スキャン")
        writeState()
    }

    func writeState() {
        guard let store else { return }
        let monitoring = isRunning
        let status = statusMessage
        let current = current
        let input = inputState()
        let bgmState = bgm?.stateForFile()
        stateQueue.async { [logger] in
            store.checkpoint()  // 本体ファイルだけを読む人にも、約1分遅れで記録が見えるように
            do {
                try StateFile.build(now: Date(), store: store, monitoring: monitoring, status: status, current: current,
                                    input: input, bgm: bgmState).write()
            } catch {
                logger.error("state write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    var classMapStatus: String {
        let v = ClassMap.shared.version
        if let e = ClassMap.shared.lastError { return "対応表 \(v)（注意: \(e)）" }
        return "対応表 \(v)"
    }

    func start() async {
        let granted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: granted = true
        case .notDetermined: granted = await AVCaptureDevice.requestAccess(for: .audio)
        default: granted = false
        }
        guard granted else {
            statusMessage = "マイクの許可がありません（システム設定 › プライバシーとセキュリティ › マイク）"
            return
        }
        recovery.requestStart(snapshot: AudioDevices.snapshot(lastUsedUID: lastUsedUID), now: Date())
        recoveryTick()
        dailyExportIfNeeded()
        writeState()
    }

    // MARK: 入力デバイスの監視と復帰（Issue #7）

    private func devicesChanged(source: String) {
        let snap = AudioDevices.snapshot(lastUsedUID: lastUsedUID)
        let wasLost = recovery.isLost
        let actions = recovery.devicesChanged(snap, now: Date())
        if snap != recovery.snapshot || !actions.isEmpty {
            logger.info("devices (\(source, privacy: .public)): usable=\(snap.usable) lastUsedListed=\(String(describing: snap.lastUsedListed), privacy: .public)")
        }
        perform(actions)
        if !wasLost && recovery.isLost { logLoss() }
    }

    private func recoveryTick() {
        if let t = bufferClock.latest { recovery.audioArrived(at: t) }
        let wasLost = recovery.isLost
        let wasRunning = recovery.phase == .running
        perform(recovery.tick(now: Date()))
        if !wasLost && recovery.isLost { logLoss() }
        if recovery.phase == .running && !wasRunning { didRecover() }
        updateStatus()
    }

    private func perform(_ actions: [InputRecovery.Action]) {
        for a in actions {
            switch a {
            case .stop: stopEngine()
            case .start: startEngine()
            }
        }
        updateStatus()
    }

    private func logLoss() {
        let d = recovery.diagnostics
        logger.error("input lost: reason=\(d.lostReason?.rawValue ?? "-", privacy: .public) listed=\(String(describing: d.listedAtLoss), privacy: .public) error=\(d.lastError ?? "-", privacy: .public)")
        writeState()
    }

    private func didRecover() {
        lastUsedUID = recovery.snapshot.uid
        lastUsedName = recovery.snapshot.name
        logger.info("input running (attempts=\(self.recovery.diagnostics.attempts))")
        writeState()
    }

    private func updateStatus() {
        let name = recovery.snapshot.name ?? lastUsedName ?? "既定の入力"
        switch recovery.phase {
        case .running:
            isRunning = true
            statusMessage = "監視中（\(name)、\(Int(sampleRate)) Hz）"
        case .starting, .verifying:
            isRunning = false
            statusMessage = "入力を開いています（\(name)）…"
        case .waiting:
            isRunning = false
            guard recovery.isLost else {
                // 起動直後や許可待ちの表示は上書きしない。構成変更での開き直し待ちだけ表示する
                if recovery.diagnostics.attempts > 0 { statusMessage = "入力を開き直しています…" }
                return
            }
            let d = recovery.diagnostics
            let since = d.lostAt.map { TimeFormat.clock.string(from: $0) } ?? "?"
            var parts = ["入力デバイスを見失いました（\(since) から）"]
            if !recovery.snapshot.usable {
                parts.append("使える入力デバイスがありません。戻ったら自動で再開します")
            } else if let next = recovery.nextAttemptAt {
                parts.append("\(d.consecutiveFailures) 回続けて開けませんでした。次の試行 \(TimeFormat.clock.string(from: next))")
            }
            statusMessage = parts.joined(separator: "。")
        }
    }

    /// state.json の `input` 欄
    private func inputState() -> StateFile.Input {
        let d = recovery.diagnostics
        func iso(_ t: Date?) -> String? { t.map { TimeFormat.iso.string(from: $0) } }
        return StateFile.Input(
            state: { switch recovery.phase {
                case .running: return "running"
                case .starting, .verifying: return "starting"
                case .waiting: return recovery.isLost ? "lost" : "waiting"
            } }(),
            device: recovery.snapshot.name ?? lastUsedName,
            device_usable: recovery.snapshot.usable,
            lost_at: iso(d.lostAt),
            lost_reason: d.lostReason?.rawValue,
            listed_at_loss: d.listedAtLoss,
            recovered_at: iso(d.recoveredAt),
            attempts: d.attempts,
            consecutive_failures: d.consecutiveFailures,
            last_attempt_at: iso(d.lastAttemptAt),
            next_attempt_at: iso(recovery.nextAttemptAt),
            last_error: d.lastError
        )
    }

    private func startEngine() {
        // 既定の入力が引けない（kAudioObjectUnknown を含む）なら開かない
        guard AudioDevices.defaultInputDevice() != nil else {
            recovery.startFailed("既定の入力デバイスを引けません", now: Date())
            return
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            recovery.startFailed("入力の形式を取得できません（\(format.sampleRate) Hz, \(format.channelCount) ch）", now: Date())
            return
        }
        let pipeline: SoundPipeline
        do { pipeline = try SoundPipeline(sampleRate: format.sampleRate) } catch {
            statusMessage = "分類器を初期化できません: \(error.localizedDescription)"
            recovery.startFailed("分類器を初期化できません", now: Date())
            return
        }
        pipeline.onSecond = { [weak self] r in
            Task { @MainActor in self?.handle(r) }
        }
        let clock = bufferClock
        let generation = clock.newGeneration()
        input.installTap(onBus: 0, bufferSize: 4800, format: format) { [weak self, weak pipeline] buffer, _ in
            clock.mark(generation)
            guard let pipeline, let mono = pipeline.makeMonoCopy(of: buffer) else { return }
            self?.audioQueue.async { pipeline.process(mono) }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            recovery.startFailed("マイクを開始できません: \(error.localizedDescription)", now: Date())
            return
        }
        self.engine = engine
        self.pipeline = pipeline
        sampleRate = format.sampleRate
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.logger.info("engine configuration changed")
                self.perform(self.recovery.configurationChanged(now: Date()))
            }
        }
        recovery.startSucceeded(now: Date())
        logger.info("engine started \(format.sampleRate, privacy: .public) Hz; waiting for audio")
    }

    private func stopEngine() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        bufferClock.newGeneration()  // 古いエンジンからの到着は数えない
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        isRunning = false
        audioQueue.sync { pipeline?.finish() }
        pipeline = nil
    }

    func shutdown() {
        recoveryTimer?.invalidate()
        stopObservingDevices?()
        stopEngine()
        for e in detector.flush() { store?.insert(e) }
        store?.flush()
        statusMessage = "停止"
        writeState()
        stateQueue.sync {}
    }

    private func handle(_ r: SecondRecord) {
        current = r
        store?.append(r)
        bgm?.handleSecond(r)
        for e in detector.feed(r) {
            store?.insert(e)
            recentEvents.insert(e, at: 0)
            if recentEvents.count > 20 { recentEvents.removeLast() }
        }
    }

    // MARK: 書き出し

    func exportToday() -> URL? {
        guard let store else { return nil }
        let day = TimeFormat.day.string(from: Date())
        return try? CSVExporter.export(day: day, store: store).first
    }

    private func dailyExportIfNeeded() {
        guard let store else { return }
        let today = TimeFormat.day.string(from: Date())
        guard today != lastExportCheckDay else { return }
        lastExportCheckDay = today
        DispatchQueue.global(qos: .utility).async { CSVExporter.exportMissingPastDays(store: store) }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            logger.error("launch at login: \(error.localizedDescription, privacy: .public)")
            statusMessage = "ログイン項目の変更に失敗: \(error.localizedDescription)"
        }
    }

}

/// タップ（オーディオスレッド）から、最後に音声バッファが届いた時刻を受け取る。
final class BufferClock: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 0
    private var last: Date?

    @discardableResult
    func newGeneration() -> Int {
        lock.lock(); defer { lock.unlock() }
        generation += 1
        last = nil
        return generation
    }

    func mark(_ g: Int) {
        lock.lock(); defer { lock.unlock() }
        if g == generation { last = Date() }
    }

    var latest: Date? {
        lock.lock(); defer { lock.unlock() }
        return last
    }
}
