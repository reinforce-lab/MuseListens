import Foundation

/// BGM ダッキングの設定（`bgm.json`）。本人が手で書き換えてよい。
struct BGMSettings: Codable, Equatable, Sendable {
    /// NHK 聞き逃しの番組ページ（貼り替えて使う）
    var page_url: String = "https://www.nhk.or.jp/radio/ondemand/detail.html?p=LG96ZW5KZ4_01"
    /// 主トリガーのキー。`right_control` / `left_control` / `right_option` / `left_option` /
    /// `right_command` / `left_command` / `right_shift` / `left_shift` / `fn`、または `keycode:<数値>`
    var trigger_key: String = "right_control"
    /// キーを離してから再開するまでの猶予（秒）
    var key_release_grace_seconds: Double = 2
    /// 下げている最中に本人の声が聞こえたら、声が止んでからこの秒数は再開しない
    var voice_hold_seconds: Double = 2
    var fade_out_seconds: Double = 0.5
    var fade_in_seconds: Double = 2.0
    /// 声だけでも下げるか。既定は off（ラジオの語りやタイピング音を声と取り違えるため。2026-12-09 の実機確認）
    var voice_starts_duck: Bool = false
    /// 副トリガー: 本人の声とみなす声のレベル（推定 dB）
    var voice_min_db: Double = 50
    /// 副トリガー: 声が続いた秒数
    var voice_min_seconds: Int = 2

    init() {}

    init(from decoder: Decoder) throws {
        // 足りない項目は既定値で補う（手で書いたファイルを壊れにくく）
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BGMSettings()
        page_url = try c.decodeIfPresent(String.self, forKey: .page_url) ?? d.page_url
        trigger_key = try c.decodeIfPresent(String.self, forKey: .trigger_key) ?? d.trigger_key
        key_release_grace_seconds = try c.decodeIfPresent(Double.self, forKey: .key_release_grace_seconds) ?? d.key_release_grace_seconds
        voice_hold_seconds = try c.decodeIfPresent(Double.self, forKey: .voice_hold_seconds) ?? d.voice_hold_seconds
        fade_out_seconds = try c.decodeIfPresent(Double.self, forKey: .fade_out_seconds) ?? d.fade_out_seconds
        fade_in_seconds = try c.decodeIfPresent(Double.self, forKey: .fade_in_seconds) ?? d.fade_in_seconds
        voice_starts_duck = try c.decodeIfPresent(Bool.self, forKey: .voice_starts_duck) ?? d.voice_starts_duck
        voice_min_db = try c.decodeIfPresent(Double.self, forKey: .voice_min_db) ?? d.voice_min_db
        voice_min_seconds = try c.decodeIfPresent(Int.self, forKey: .voice_min_seconds) ?? d.voice_min_seconds
    }

    static var fileURL: URL { Config.baseDirectory.appendingPathComponent("bgm.json") }

    static func load(from url: URL = fileURL) -> BGMSettings {
        guard let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(BGMSettings.self, from: data) else {
            return BGMSettings()
        }
        return s
    }

    func save(to url: URL = fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(self).write(to: url, options: .atomic)
    }

    /// プレイヤーが開いてよいページか（NHK のページだけ）
    static func isAllowedHost(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https" || url.scheme == "about" || url.scheme == "blob" else { return false }
        if url.scheme != "https" { return true }
        guard let host = url.host?.lowercased() else { return false }
        return ["nhk.or.jp", "nhk.jp"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// 主トリガーのキー。修飾キーは左右を区別して、デバイス依存のフラグで見る。
struct TriggerKey: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// 修飾キー（flagsChanged で、デバイス依存フラグのビットを見る）
        case modifier(keyCode: Int64, deviceMask: UInt64)
        /// 通常キー（keyDown / keyUp）
        case key(keyCode: Int64)
    }
    let name: String
    let kind: Kind

    /// IOKit の NX_DEVICE*KEYMASK に対応するビット
    static let table: [String: Kind] = [
        "left_control": .modifier(keyCode: 59, deviceMask: 0x0000_0001),
        "right_control": .modifier(keyCode: 62, deviceMask: 0x0000_2000),
        "left_shift": .modifier(keyCode: 56, deviceMask: 0x0000_0002),
        "right_shift": .modifier(keyCode: 60, deviceMask: 0x0000_0004),
        "left_command": .modifier(keyCode: 55, deviceMask: 0x0000_0008),
        "right_command": .modifier(keyCode: 54, deviceMask: 0x0000_0010),
        "left_option": .modifier(keyCode: 58, deviceMask: 0x0000_0020),
        "right_option": .modifier(keyCode: 61, deviceMask: 0x0000_0040),
        "fn": .modifier(keyCode: 63, deviceMask: 0x0080_0000),
    ]

    static func parse(_ s: String) -> TriggerKey? {
        let n = s.trimmingCharacters(in: .whitespaces).lowercased()
        if let k = table[n] { return TriggerKey(name: n, kind: k) }
        if n.hasPrefix("keycode:"), let code = Int64(n.dropFirst(8)), code >= 0 {
            return TriggerKey(name: n, kind: .key(keyCode: code))
        }
        return nil
    }

    enum EventKind { case flagsChanged, keyDown, keyUp }

    /// キーイベントを、このキーの「押された／離された／無関係」に読み替える。
    /// 戻り値: true = 押下、false = 解放、nil = 無関係（オートリピートの keyDown も nil）
    func interpret(_ event: EventKind, keyCode: Int64, flags: UInt64, isRepeat: Bool = false) -> Bool? {
        switch kind {
        case .modifier(let code, let mask):
            guard event == .flagsChanged, keyCode == code else { return nil }
            return flags & mask != 0
        case .key(let code):
            guard keyCode == code else { return nil }
            switch event {
            case .keyDown: return isRepeat ? nil : true
            case .keyUp: return false
            case .flagsChanged: return nil
            }
        }
    }
}

/// ダッキングの判断（I/O を持たない純粋なロジック）。
///
/// - 主トリガー（キー）: 押した瞬間に下げる。離したら `grace` 秒（既定2秒）の猶予のあと再開。再押下で猶予はリセット。
/// - 声: 下げている最中に本人の声らしい秒があれば、声が止んでから `voiceHold` 秒は再開しない（話し続けている間に戻らない）。
/// - 声だけで下げる（`voiceStartsDuck`）は既定で off。実機で、BGM の解説の声やタイピング音を声と取り違えたため。
///   on にした場合は、本人の声らしい秒が `voiceMinSeconds` 続いたら下げる（主・副は OR）。
///   声で下げた直後に、止めたとたん声も止んだら、BGM 自体の声だったとみなしてすぐ戻し、
///   しばらく声では下げない（休みは誤検出のたびに倍、最大20分）。
struct DuckingController: Sendable {
    enum Trigger: String, Sendable { case key, voice }
    enum Action: Equatable, Sendable { case duck(Trigger), resume }

    var grace: TimeInterval = 2
    var voiceHold: TimeInterval = 2
    var voiceStartsDuck = false
    var voiceMinSeconds = 2
    /// 声で下げたあと、本人の声が続いているかを見る時間（記録の時刻で、止めた時点から）
    var verifyWindow: TimeInterval = 3
    /// 分類の遅れ（音から1秒レコードが出るまで）を見込んだ余裕
    var classificationLatency: TimeInterval = 2.5
    var cooldownBase: TimeInterval = 120
    var cooldownMax: TimeInterval = 1200

    /// プレイヤーが（本人の意図で）再生中か。ダッキング中は、止める前の状態を覚えている。
    private(set) var playerPlaying = false
    private(set) var ducked = false
    private(set) var keyHeld = false
    private(set) var resumeAt: Date?
    private(set) var duckedAt: Date?
    private(set) var lastTrigger: Trigger?
    private(set) var voiceCooldownUntil: Date?
    private(set) var falseVoiceTriggers = 0
    private var voiceStreak = 0
    private var verifyDeadline: Date?
    private var voiceAfterDuck = false

    /// プレイヤーの再生状態（本人が再生・停止した時、ページから読んだ時）。ダッキング中は無視する。
    mutating func setPlayerPlaying(_ playing: Bool) {
        guard !ducked else { return }
        playerPlaying = playing
    }

    /// 本人がダッキング中にプレイヤーを操作した時など、ダッキングを取りやめる。
    mutating func cancel() {
        ducked = false; resumeAt = nil; verifyDeadline = nil
    }

    mutating func keyDown(now: Date) -> [Action] {
        guard !keyHeld else { return [] }
        keyHeld = true
        resumeAt = nil
        if ducked {
            lastTrigger = .key
            verifyDeadline = nil  // キーが押されたなら本人が話している
            return []
        }
        guard playerPlaying else { return [] }
        return duck(.key, now: now)
    }

    mutating func keyUp(now: Date) -> [Action] {
        guard keyHeld else { return [] }
        keyHeld = false
        if ducked { resumeAt = max(resumeAt ?? .distantPast, now.addingTimeInterval(grace)) }
        return []
    }

    /// 1秒レコードごと。`at` はその秒の時刻（記録の時刻）、`now` は今。
    mutating func second(isUserVoice: Bool, at: Date, now: Date) -> [Action] {
        voiceStreak = isUserVoice ? voiceStreak + 1 : 0
        if ducked {
            guard isUserVoice else { return [] }
            if let d = duckedAt, at >= d { voiceAfterDuck = true }
            if !keyHeld { resumeAt = max(resumeAt ?? .distantPast, now.addingTimeInterval(voiceHold)) }
            return []
        }
        guard voiceStartsDuck, playerPlaying, voiceStreak >= voiceMinSeconds else { return [] }
        if let c = voiceCooldownUntil, now < c { return [] }
        let a = duck(.voice, now: now)
        verifyDeadline = now.addingTimeInterval(verifyWindow + classificationLatency)
        voiceAfterDuck = false
        resumeAt = keyHeld ? nil : now.addingTimeInterval(voiceHold)
        return a
    }

    mutating func tick(now: Date) -> [Action] {
        guard ducked else { return [] }
        if let v = verifyDeadline, now >= v {
            verifyDeadline = nil
            if lastTrigger == .voice && !voiceAfterDuck && !keyHeld {
                // 止めたら声も止んだ: BGM 自体の声だった
                falseVoiceTriggers += 1
                let cd = min(cooldownMax, cooldownBase * pow(2, Double(falseVoiceTriggers - 1)))
                voiceCooldownUntil = now.addingTimeInterval(cd)
                return resume()
            }
            if voiceAfterDuck { falseVoiceTriggers = 0 }
        }
        if !keyHeld, let r = resumeAt, now >= r { return resume() }
        return []
    }

    private mutating func duck(_ t: Trigger, now: Date) -> [Action] {
        ducked = true
        duckedAt = now
        lastTrigger = t
        voiceStreak = 0
        return [.duck(t)]
    }

    private mutating func resume() -> [Action] {
        ducked = false
        resumeAt = nil
        verifyDeadline = nil
        return [.resume]
    }

    /// 1秒レコードが「本人の声」らしいか。BGM（音楽が主体の秒）では立たない。
    static func isUserVoice(_ r: SecondRecord, minDB: Double) -> Bool {
        guard r.dominantClass == SoundClass.voice.rawValue, (r.classDB[.voice] ?? 0) >= minDB else { return false }
        let musicLabels: Set<String> = ["music", "orchestra", "piano", "keyboard_musical", "violin_fiddle", "guitar",
                                        "acoustic_guitar", "singing", "choir_singing", "wind_instrument", "brass_instrument"]
        let music = r.labels.filter { musicLabels.contains($0.label) }.map(\.confidence).max() ?? 0
        return music < 0.5
    }
}
