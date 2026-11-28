import Foundation

/// 1秒ぶんの特徴量レコード（CSVの1行）。
struct SecondRecord: Sendable {
    let timestamp: Date
    let overallDB: Double
    let peakDB: Double
    /// 該当音が無い種類はキー自体が無い（CSVでは空欄）。
    let classDB: [SoundClass: Double]
    /// `voice` / `impact` / `mechanical` / `other` / `silence`
    let dominantClass: String
    let confidence: Double
    let topLabel: String
    let topLabelConfidence: Double
    let crestDB: Double
    /// 証拠層: 分類器のラベルと確からしさ（確からしさの高い順、Config.labelsMinConfidence 以上、
    /// 上限 Config.labelsMaxCount 件）。最上位でない背景の音（音楽など）もここに残る。
    var labels: [LabelScore] = []
    /// この秒の分類に使った対応表の版
    let classMapVersion: String

    var unixSeconds: Int { Int(timestamp.timeIntervalSince1970.rounded(.down)) }
}

/// 分類器の1ラベルとその確からしさ。JSON では `["speech",0.92]`（[ラベル, 確からしさ] の2要素配列）。
struct LabelScore: Sendable, Codable, Equatable {
    let label: String
    let confidence: Double

    init(label: String, confidence: Double) { self.label = label; self.confidence = confidence }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        label = try c.decode(String.self)
        confidence = try c.decode(Double.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(label)
        try c.encode(confidence)
    }
}

extension SecondRecord {
    /// `labels` 列の JSON 表現: `[["speech",0.91],["music",0.41]]`（確からしさの高い順、小数2桁）。
    /// 容量を抑えるため、キー名を省いた [ラベル, 確からしさ] の配列にしている。
    static func labelsJSON(_ labels: [LabelScore]) -> String {
        let items = labels.map { l -> String in
            let name = l.label.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "[\"\(name)\",\(String(format: "%.2f", l.confidence))]"
        }
        return "[" + items.joined(separator: ",") + "]"
    }
}

/// ある種類の音が一定レベルを一定時間超えた区間。
struct SoundEvent: Sendable, Identifiable {
    var id: String { "\(soundClass.rawValue)-\(Int(start.timeIntervalSince1970))" }
    let start: Date
    let end: Date          // 区間の終わり（最後の秒の終端、排他的）
    let soundClass: SoundClass
    let maxDB: Double
    let avgDB: Double      // エネルギー平均

    var duration: Double { end.timeIntervalSince(start) }
}
