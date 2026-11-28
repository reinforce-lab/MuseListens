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

