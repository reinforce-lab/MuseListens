import Foundation

/// 記録上の4分類。SoundAnalysis の細かいラベルをここへ潰して使う。
enum SoundClass: String, CaseIterable, Sendable {
    case voice, impact, mechanical, other

    var displayName: String {
        switch self {
        case .voice: "声"
        case .impact: "衝撃音"
        case .mechanical: "機械・家電"
        case .other: "その他"
        }
    }

    var symbol: String {
        switch self {
        case .voice: "person.wave.2"
        case .impact: "burst"
        case .mechanical: "fan"
        case .other: "waveform"
        }
    }
}

/// SoundAnalysis (.version1) のラベル → 4分類 の対応表。
/// 対応表に無いラベルはすべて `.other`。`silence` だけは分類なし扱い。
enum ClassMapper {
    static let voice: Set<String> = [
        "speech", "conversation", "chatter", "babble", "crowd", "shout", "yell", "screaming",
        "children_shouting", "battle_cry", "whispering", "singing", "choir_singing", "rapping",
        "humming", "yodeling", "laughter", "belly_laugh", "giggling", "chuckle_chortle", "snicker",
        "baby_laughter", "crying_sobbing", "baby_crying", "sigh", "gasp", "cough", "sneeze",
        "hiccup", "burp", "nose_blowing", "whistling", "booing", "cheering",
    ]

    static let impact: Set<String> = [
        "door_slam", "door", "knock", "thump_thud", "tap", "slap_smack", "clapping", "finger_snapping",
        "hammer", "chopping_food", "chopping_wood", "dishes_pots_pans", "cutlery_silverware",
        "glass_clink", "glass_breaking", "coin_dropping", "drawer_open_close", "keys_jangling",
        "bowling_impact", "boom", "wood_cracking", "crushing", "basketball_bounce",
        "drum", "bass_drum", "snare_drum", "percussion", "click",
    ]

    static let mechanical: Set<String> = [
        "blender", "vacuum_cleaner", "hair_dryer", "electric_shaver", "toothbrush", "microwave_oven",
        "mechanical_fan", "air_conditioner", "power_tool", "drill", "saw", "chainsaw", "hedge_trimmer",
        "lawn_mower", "sewing_machine", "printer", "water_pump", "engine", "engine_idling",
        "engine_starting", "engine_accelerating_revving", "engine_knocking", "ratchet_and_pawl",
        "typewriter", "boiling", "frying_food", "water_tap_faucet", "sink_filling_washing",
        "bathtub_filling_washing", "toilet_flush", "beep", "alarm_clock", "smoke_detector",
    ]

    static let ignored: Set<String> = ["silence"]

    static func map(_ label: String) -> SoundClass? {
        if ignored.contains(label) { return nil }
        if voice.contains(label) { return .voice }
        if impact.contains(label) { return .impact }
        if mechanical.contains(label) { return .mechanical }
        return .other
    }
}
