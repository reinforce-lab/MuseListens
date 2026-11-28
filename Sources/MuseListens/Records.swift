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
    /// この秒の分類に使った対応表の版
    let classMapVersion: String

    var unixSeconds: Int { Int(timestamp.timeIntervalSince1970.rounded(.down)) }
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
