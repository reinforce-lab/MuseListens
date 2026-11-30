import Foundation

/// 入力デバイス（システムの既定の入力）の、ある時点での見え方。
struct DeviceSnapshot: Equatable, Sendable {
    /// 既定の入力デバイスの UID（引けなければ nil）
    var uid: String?
    var name: String?
    /// 開ける見込みがあるか: 一覧にあり、生きていて、入力チャンネルを持つ
    var usable: Bool
    /// 最後に使えていたデバイス（UID）が、OS のデバイス一覧にまだあるか
    var lastUsedListed: Bool?

    static let none = DeviceSnapshot(uid: nil, name: nil, usable: false, lastUsedListed: nil)
}

/// 入力デバイスを見失ったときの記録と、復帰の判断（I/O を持たない純粋なロジック）。
///
/// 方針（Issue #7）
/// - 開き直しを試すのは、デバイスの使える／使えないが **反転した時** と、エンジンの構成変更の時だけ。
///   無関係な通知では何もしない。
/// - 通知は連射されるので、試行は `debounce` 秒待って1回にまとめる（coalesce）。
/// - 開けなかった、または開けたのに音が来なかった時は失敗として数え、デバイスが一覧に見えている間だけ、
///   30秒・1分・2分…最大10分の間隔を空けて静かに再試行する。
/// - 復帰の成功は「開けた」ではなく **「開いたあと実際に音声バッファが届いた」** で判定する。
struct InputRecovery: Sendable {
    enum Phase: Equatable, Sendable {
        /// 止まっていて、次の試行を待っている
        case waiting
        /// エンジンの開始を指示した（結果待ち）
        case starting
        /// 開始できた。この時刻までに音声が届くかを見ている
        case verifying(deadline: Date)
        /// 音声が届いている
        case running
    }

    enum Action: Equatable, Sendable { case start, stop }

    /// 見失った理由（state.json に出す値）
    enum LossReason: String, Sendable {
        /// 既定の入力デバイスが無い／一覧から消えた
        case notListed = "not_listed"
        /// 一覧にはあるが、エンジンを開始できなかった
        case failedToStart = "failed_to_start"
        /// 開始はできたが、音声バッファが届かなかった（または途絶えた）
        case noAudio = "no_audio"
    }

    struct Diagnostics: Equatable, Sendable {
        var lostAt: Date?
        var lostReason: LossReason?
        /// 見失った時点で、最後に使えていたデバイスが OS の一覧にあったか
        var listedAtLoss: Bool?
        var recoveredAt: Date?
        var attempts = 0
        var consecutiveFailures = 0
        var lastAttemptAt: Date?
        var lastError: String?
    }

    // 設定
    var debounce: TimeInterval = 2
    var verifyWindow: TimeInterval = 5
    var stallTimeout: TimeInterval = 10
    var backoffBase: TimeInterval = 30
    var backoffMax: TimeInterval = 600

    private(set) var phase: Phase = .waiting
    private(set) var snapshot: DeviceSnapshot = .none
    private(set) var pendingAttemptAt: Date?
    private(set) var diagnostics = Diagnostics()
    /// 今、見失っている最中か（復帰したら false）
    private(set) var isLost = false
    private var lastFailureAt: Date?
    private var lastAudioAt: Date?

    /// 失敗が n 回続いたあとの待ち時間。30秒・1分・2分・4分・8分・10分（以後10分）。
    func backoff(afterFailures n: Int) -> TimeInterval {
        guard n > 0 else { return 0 }
        return min(backoffMax, backoffBase * pow(2, Double(n - 1)))
    }

    /// 次の試行の予定時刻（state.json 用）
    var nextAttemptAt: Date? {
        if let p = pendingAttemptAt { return p }
        guard phase == .waiting, snapshot.usable, let f = lastFailureAt, diagnostics.consecutiveFailures > 0 else { return nil }
        return f.addingTimeInterval(backoff(afterFailures: diagnostics.consecutiveFailures))
    }

    // MARK: 入力

    /// 起動時: すぐに1回試す。
    mutating func requestStart(snapshot s: DeviceSnapshot, now: Date) {
        snapshot = s
        pendingAttemptAt = now
    }

    /// CoreAudio のデバイス一覧／既定の入力が変わった通知。
    mutating func devicesChanged(_ s: DeviceSnapshot, now: Date) -> [Action] {
        let old = snapshot
        snapshot = s
        switch phase {
        case .running, .verifying, .starting:
            if !s.usable {
                lose(.notListed, listed: s.lastUsedListed, error: nil, now: now)
                return [.stop]
            }
            if s.uid != old.uid {
                // 既定の入力が別のデバイスに替わった: 開き直す（まとめて1回）
                phase = .waiting
                schedule(now.addingTimeInterval(debounce))
                return [.stop]
            }
            return []
        case .waiting:
            // 使えない → 使える、または使えるデバイスが替わった時だけ試す
            if s.usable && (!old.usable || s.uid != old.uid) {
                schedule(now.addingTimeInterval(debounce))
            }
            if !s.usable { pendingAttemptAt = nil }
            return []
        }
    }

    /// AVAudioEngine の構成変更通知。動いていれば止めて、まとめて1回開き直す。
    mutating func configurationChanged(now: Date) -> [Action] {
        switch phase {
        case .running, .verifying, .starting:
            phase = .waiting
            schedule(now.addingTimeInterval(debounce))
            return [.stop]
        case .waiting:
            if snapshot.usable { schedule(now.addingTimeInterval(debounce)) }
            return []
        }
    }

    /// エンジンを開始できた。
    mutating func startSucceeded(now: Date) {
        guard phase == .starting else { return }
        phase = .verifying(deadline: now.addingTimeInterval(verifyWindow))
    }

    /// エンジンを開始できなかった（デバイスが引けない場合も含む）。
    mutating func startFailed(_ error: String, now: Date) {
        guard phase == .starting else { return }
        fail(snapshot.usable ? .failedToStart : .notListed, error: error, now: now)
    }

    /// 音声バッファが届いた時刻を知らせる（定期的に、最新の時刻だけでよい）。
    mutating func audioArrived(at t: Date) {
        lastAudioAt = t
        if case .verifying = phase {
            phase = .running
            diagnostics.consecutiveFailures = 0
            lastFailureAt = nil
            if isLost {
                isLost = false
                diagnostics.recoveredAt = t
            }
        }
    }

    /// 1秒ごとに呼ぶ。予定の試行・確認期限・音の途絶えを見る。
    mutating func tick(now: Date) -> [Action] {
        switch phase {
        case .starting:
            return []
        case .verifying(let deadline):
            if let a = lastAudioAt, a >= deadline.addingTimeInterval(-verifyWindow) {
                audioArrived(at: a)
                return []
            }
            if now >= deadline {
                fail(.noAudio, error: "開始後 \(Int(verifyWindow)) 秒、音声が届きませんでした", now: now)
                return [.stop]
            }
            return []
        case .running:
            if let a = lastAudioAt, now.timeIntervalSince(a) > stallTimeout {
                lose(.noAudio, listed: snapshot.lastUsedListed, error: "音声が \(Int(stallTimeout)) 秒以上途絶えました", now: now)
                diagnostics.consecutiveFailures += 1
                lastFailureAt = now
                return [.stop]
            }
            return []
        case .waiting:
            if pendingAttemptAt == nil, let next = nextAttemptAt { pendingAttemptAt = next }
            guard let due = pendingAttemptAt, now >= due else { return [] }
            pendingAttemptAt = nil
            guard snapshot.usable else { return [] }
            phase = .starting
            diagnostics.attempts += 1
            diagnostics.lastAttemptAt = now
            return [.start]
        }
    }

    // MARK: 内部

    private mutating func schedule(_ t: Date) {
        // 合体: すでに予定があれば、その予定を後ろへずらすだけ（試行は1回）
        pendingAttemptAt = max(pendingAttemptAt ?? t, t)
    }

    private mutating func lose(_ reason: LossReason, listed: Bool?, error: String?, now: Date) {
        phase = .waiting
        pendingAttemptAt = nil
        if !isLost {
            isLost = true
            diagnostics.lostAt = now
            diagnostics.lostReason = reason
            diagnostics.listedAtLoss = listed
            diagnostics.recoveredAt = nil
        }
        if let error { diagnostics.lastError = error }
    }

    private mutating func fail(_ reason: LossReason, error: String, now: Date) {
        lose(reason, listed: snapshot.lastUsedListed, error: error, now: now)
        diagnostics.consecutiveFailures += 1
        lastFailureAt = now
    }
}
