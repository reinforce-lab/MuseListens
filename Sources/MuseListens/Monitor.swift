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
    private let engine = AVAudioEngine()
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
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.restart(reason: "入力デバイスの構成が変わりました") }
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
        writeState()
    }

    func writeState() {
        guard let store else { return }
        let monitoring = isRunning
        let status = statusMessage
        let current = current
        stateQueue.async { [logger] in
            store.checkpoint()  // 本体ファイルだけを読む人にも、約1分遅れで記録が見えるように
            do {
                try StateFile.build(now: Date(), store: store, monitoring: monitoring, status: status, current: current).write()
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
        startEngine()
        dailyExportIfNeeded()
        writeState()
    }

    private func startEngine() {
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            statusMessage = "入力デバイスがありません"
            return
        }
        let pipeline: SoundPipeline
        do { pipeline = try SoundPipeline(sampleRate: format.sampleRate) } catch {
            statusMessage = "分類器を初期化できません: \(error.localizedDescription)"
            return
        }
        pipeline.onSecond = { [weak self] r in
            Task { @MainActor in self?.handle(r) }
        }
        self.pipeline = pipeline
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4800, format: format) { [weak self, weak pipeline] buffer, _ in
            guard let pipeline, let mono = pipeline.makeMonoCopy(of: buffer) else { return }
            self?.audioQueue.async { pipeline.process(mono) }
        }
        engine.prepare()
        do {
            try engine.start()
            isRunning = true
            statusMessage = "監視中（\(Self.inputDeviceName())、\(Int(format.sampleRate)) Hz）"
            logger.info("started \(format.sampleRate, privacy: .public) Hz")
        } catch {
            input.removeTap(onBus: 0)
            isRunning = false
            statusMessage = "マイクを開始できません: \(error.localizedDescription)"
        }
    }

    private func stopEngine() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        audioQueue.sync { pipeline?.finish() }
        pipeline = nil
    }

    func restart(reason: String) {
        logger.info("restart: \(reason, privacy: .public)")
        stopEngine()
        startEngine()
    }

    func shutdown() {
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

    private static func inputDeviceName() -> String {
        AVCaptureDevice.default(for: .audio)?.localizedName ?? "既定の入力"
    }
}
