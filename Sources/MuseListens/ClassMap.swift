import Foundation
import OSLog

/// 分類器のラベル → 記録上の分類 の対応表。
///
/// コードに埋め込まず `class-map.json`（データフォルダ）から読む。ファイルが無ければ既定の表を書き出す。
/// ファイルを書き換えると、約1分以内に自動で読み直す（読めなければ直前の表を使い続ける）。
/// 対応表の版 `version` は1秒レコードの `class_map` 列に残るので、表を直した前後のデータを区別できる。
struct ClassMapFile: Codable {
    var version: String
    var note: String?
    /// 対応表に無いラベルの行き先
    var default_class: String
    /// 分類なしとして扱うラベル（silence など）
    var ignore: [String]
    /// 分類名 → ラベルの一覧。v1 で使える分類名は voice / impact / mechanical / other
    var classes: [String: [String]]

    static let builtIn = ClassMapFile(
        version: "builtin-1",
        note: "SoundAnalysis .version1 のラベルを分類へ対応させる表。ラベル一覧は `MuseListens --labels`。version を変えてから保存すると、記録の class_map 列で前後を区別できる。",
        default_class: "other",
        ignore: ["silence"],
        classes: [
            "voice": [
                "speech", "conversation", "chatter", "babble", "crowd", "shout", "yell", "screaming",
                "children_shouting", "battle_cry", "whispering", "singing", "choir_singing", "rapping", "humming",
                "yodeling", "laughter", "belly_laugh", "giggling", "chuckle_chortle", "snicker", "baby_laughter",
                "crying_sobbing", "baby_crying", "sigh", "gasp", "cough", "sneeze", "hiccup", "burp", "nose_blowing",
                "whistling", "booing", "cheering",
            ],
            "impact": [
                "door_slam", "door", "knock", "thump_thud", "tap", "slap_smack", "clapping", "finger_snapping",
                "hammer", "chopping_food", "chopping_wood", "dishes_pots_pans", "cutlery_silverware", "glass_clink",
                "glass_breaking", "coin_dropping", "drawer_open_close", "keys_jangling", "bowling_impact", "boom",
                "wood_cracking", "crushing", "basketball_bounce", "drum", "bass_drum", "snare_drum", "percussion",
                "click",
            ],
            "mechanical": [
                "blender", "vacuum_cleaner", "hair_dryer", "electric_shaver", "toothbrush", "microwave_oven",
                "mechanical_fan", "air_conditioner", "power_tool", "drill", "saw", "chainsaw", "hedge_trimmer",
                "lawn_mower", "sewing_machine", "printer", "water_pump", "engine", "engine_idling",
                "engine_starting", "engine_accelerating_revving", "engine_knocking", "ratchet_and_pawl",
                "typewriter", "boiling", "frying_food", "water_tap_faucet", "sink_filling_washing",
                "bathtub_filling_washing", "toilet_flush", "beep", "alarm_clock", "smoke_detector",
            ],
            "other": [],
        ]
    )
}

final class ClassMap: @unchecked Sendable {
    static let shared = ClassMap()

    private let lock = NSLock()
    private var table: [String: SoundClass] = [:]
    private var ignored: Set<String> = []
    private var defaultClass: SoundClass = .other
    private var _version = ""
    private var loadedModified: Date?
    private var _lastError: String?
    private let logger = Logger(subsystem: Config.subsystem, category: "ClassMap")

    static var defaultFileURL: URL { Config.baseDirectory.appendingPathComponent("class-map.json") }
    static var fileURL: URL { shared.fileURL }

    let fileURL: URL

    init(fileURL: URL = ClassMap.defaultFileURL) {
        self.fileURL = fileURL
        apply(.builtIn)
    }

    var version: String { lock.lock(); defer { lock.unlock() }; return _version }
    var lastError: String? { lock.lock(); defer { lock.unlock() }; return _lastError }

    func map(_ label: String) -> SoundClass? {
        lock.lock(); defer { lock.unlock() }
        if ignored.contains(label) { return nil }
        return table[label] ?? defaultClass
    }

    /// 設定ファイルを読む。無ければ既定の表を書き出してから読む。
    func loadOrInstall() {
        let url = fileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try enc.encode(ClassMapFile.builtIn).write(to: url, options: .atomic)
            } catch {
                setError("既定の対応表を書き出せません: \(error.localizedDescription)")
                return
            }
        }
        _ = reloadIfChanged(force: true)
    }

    /// ファイルの更新時刻が変わっていれば読み直す。読み直したら true。
    @discardableResult
    func reloadIfChanged(force: Bool = false) -> Bool {
        let url = fileURL
        // URL.resourceValues は同じURLインスタンスで値をキャッシュするので使わない（変更に気づけない）
        guard let mod = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else {
            return false
        }
        lock.lock(); let same = loadedModified == mod; lock.unlock()
        if same && !force { return false }
        do {
            let file = try JSONDecoder().decode(ClassMapFile.self, from: Data(contentsOf: url))
            apply(file)
            lock.lock(); loadedModified = mod; lock.unlock()
            logger.info("class map loaded: \(file.version, privacy: .public)")
            return true
        } catch {
            lock.lock(); loadedModified = mod; lock.unlock()  // 同じ壊れたファイルを毎分読み直さない
            setError("対応表を読めません（直前の表を使用中）: \(error.localizedDescription)")
            return false
        }
    }

    private func apply(_ file: ClassMapFile) {
        var t: [String: SoundClass] = [:]
        var problems: [String] = []
        for (name, labels) in file.classes {
            guard let c = SoundClass(rawValue: name) else { problems.append("未知の分類名 \(name)"); continue }
            for l in labels {
                if let prev = t[l], prev != c { problems.append("\(l) が \(prev.rawValue) と \(name) に重複") }
                t[l] = c
            }
        }
        let def = SoundClass(rawValue: file.default_class) ?? .other
        lock.lock()
        table = t
        ignored = Set(file.ignore)
        defaultClass = def
        _version = file.version
        _lastError = problems.isEmpty ? nil : problems.joined(separator: "; ")
        lock.unlock()
    }

    private func setError(_ msg: String) {
        logger.error("\(msg, privacy: .public)")
        lock.lock(); _lastError = msg; lock.unlock()
    }
}
