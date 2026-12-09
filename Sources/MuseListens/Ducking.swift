import Foundation

/// ダッキングの設定（`ducking.json`）。本人が手で書き換えてよい。
struct DuckingSettings: Codable, Equatable, Sendable {
    /// 音声入力のキー。`right_control` / `left_control` / `right_option` / `left_option` /
    /// `right_command` / `left_command` / `right_shift` / `left_shift` / `fn`、または `keycode:<数値>`
    var trigger_key: String = "right_control"
    /// キーを離してから音量を戻し始めるまでの猶予（秒）
    var key_release_grace_seconds: Double = 2
    /// 下げる時・戻す時のフェードの長さ（秒）
    var fade_out_seconds: Double = 0.4
    var fade_in_seconds: Double = 1.5
    /// 下げる先（元の音量に対する割合。0 で無音）
    var duck_level: Double = 0.2

    init() {}

    init(from decoder: Decoder) throws {
        // 足りない項目は既定値で補う（手で書いたファイルを壊れにくく）。知らない項目は無視する
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DuckingSettings()
        trigger_key = try c.decodeIfPresent(String.self, forKey: .trigger_key) ?? d.trigger_key
        key_release_grace_seconds = max(0, try c.decodeIfPresent(Double.self, forKey: .key_release_grace_seconds) ?? d.key_release_grace_seconds)
        fade_out_seconds = max(0, try c.decodeIfPresent(Double.self, forKey: .fade_out_seconds) ?? d.fade_out_seconds)
        fade_in_seconds = max(0, try c.decodeIfPresent(Double.self, forKey: .fade_in_seconds) ?? d.fade_in_seconds)
        duck_level = min(1, max(0, try c.decodeIfPresent(Double.self, forKey: .duck_level) ?? d.duck_level))
    }

    static var fileURL: URL { Config.baseDirectory.appendingPathComponent("ducking.json") }
    /// #8 の版の設定ファイル。`ducking.json` が無い時だけ、キーの設定などを引き継ぐ
    static var legacyURL: URL { Config.baseDirectory.appendingPathComponent("bgm.json") }

    static func load(from url: URL = fileURL, legacy: URL? = legacyURL) -> DuckingSettings {
        for u in [url] + (legacy.map { [$0] } ?? []) {
            if let data = try? Data(contentsOf: u), let s = try? JSONDecoder().decode(DuckingSettings.self, from: data) { return s }
        }
        return DuckingSettings()
    }

    func save(to url: URL = fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(self).write(to: url, options: .atomic)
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

/// ダッキングの判断（I/O を持たない純粋なロジック）。下げる・戻すはシステムの出力音量で行う（#10）。
///
/// - 音声入力のキーを押した瞬間に下げる。押している間は下げたまま。
/// - 離したら `grace` 秒（既定2秒）待ってから戻す。待っている間にまた押したら、待ちはリセット。
/// - 声やマイク入力では一切判断しない（本人の指示、2026-12-09）。
struct DuckingController: Sendable {
    enum Action: Equatable, Sendable { case duck, resume }

    var grace: TimeInterval = 2

    /// ダッキングを使えるか（出力音量を変えられない時などは false）
    private(set) var enabled = true
    private(set) var ducked = false
    private(set) var keyHeld = false
    private(set) var resumeAt: Date?
    private(set) var duckedAt: Date?

    mutating func setEnabled(_ on: Bool) { enabled = on }

    /// 本人が下げている最中に音量を変えた時など、ダッキングを取りやめる（戻さない）。
    mutating func cancel() {
        ducked = false
        resumeAt = nil
    }

    mutating func keyDown(now: Date) -> [Action] {
        guard !keyHeld else { return [] }
        keyHeld = true
        resumeAt = nil
        guard !ducked else { return [] }
        guard enabled else { return [] }
        ducked = true
        duckedAt = now
        return [.duck]
    }

    mutating func keyUp(now: Date) -> [Action] {
        guard keyHeld else { return [] }
        keyHeld = false
        if ducked { resumeAt = now.addingTimeInterval(grace) }
        return []
    }

    mutating func tick(now: Date) -> [Action] {
        guard ducked, !keyHeld, let r = resumeAt, now >= r else { return [] }
        ducked = false
        resumeAt = nil
        return [.resume]
    }
}
