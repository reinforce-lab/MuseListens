import Foundation
import AVFoundation
@testable import MuseListens

/// テスト共通の道具。音は合成し、実際のマイクやファイルは使わない。
enum TestSupport {
    static let sampleRate = 48_000.0
    /// 2026-11-28 00:00:00 （テスト実行環境のタイムゾーン基準で日を作る）
    static let baseDate: Date = TimeFormat.calendar.date(from: DateComponents(year: 2026, month: 11, day: 28))!

    static func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("MuseListensTests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func noise(seconds: Double, amplitude: Float, seed: UInt64 = 1) -> [Float] {
        var g = SplitMix(seed: seed)
        return (0..<Int(seconds * sampleRate)).map { _ in (Float(g.nextUnit()) * 2 - 1) * amplitude }
    }

    static func sine(seconds: Double, frequency: Double, amplitude: Float) -> [Float] {
        (0..<Int(seconds * sampleRate)).map { Float(sin(2 * .pi * frequency * Double($0) / sampleRate)) * amplitude }
    }

    /// 減衰するノイズバースト（物がぶつかった音の代わり）を指定時刻に足す。
    static func addBurst(_ x: inout [Float], at t: Double, amplitude: Float, seed: UInt64 = 7) {
        var g = SplitMix(seed: seed)
        let i0 = Int(t * sampleRate)
        for k in 0..<Int(0.08 * sampleRate) where i0 + k < x.count {
            let env = Float(exp(-Double(k) / sampleRate * 60))
            x[i0 + k] += (Float(g.nextUnit()) * 2 - 1) * amplitude * env
        }
    }

    /// 音節のような包絡（立ち上がり40ms・保持150ms・減衰50ms・休み100ms）を持つ音。
    static func syllables(seconds: Double, amplitude: Float) -> [Float] {
        let tone = sine(seconds: seconds, frequency: 220, amplitude: amplitude)
        let period = 0.34
        return tone.enumerated().map { i, v in
            let t = (Double(i) / sampleRate).truncatingRemainder(dividingBy: period)
            let env: Double
            switch t {
            case ..<0.04: env = t / 0.04
            case ..<0.19: env = 1
            case ..<0.24: env = 1 - (t - 0.19) / 0.05
            default: env = 0.02
            }
            return v * Float(env)
        }
    }

    /// 合成音をパイプラインへ流し、1秒レコードを返す。
    static func run(_ samples: [Float], classMap: ClassMap = ClassMap(fileURL: tempDir().appendingPathComponent("m.json"))) throws -> [SecondRecord] {
        let p = try SoundPipeline(sampleRate: sampleRate, classMap: classMap) { baseDate.addingTimeInterval(TimeInterval($0)) }
        var out: [SecondRecord] = []
        p.onSecond = { out.append($0) }
        let chunk = 4800
        var i = 0
        while i < samples.count {
            let n = min(chunk, samples.count - i)
            let buf = AVAudioPCMBuffer(pcmFormat: p.monoFormat, frameCapacity: AVAudioFrameCount(n))!
            buf.frameLength = AVAudioFrameCount(n)
            samples.withUnsafeBufferPointer { src in
                buf.floatChannelData![0].update(from: src.baseAddress! + i, count: n)
            }
            p.process(buf)
            i += n
        }
        p.finish()
        return out.sorted { $0.timestamp < $1.timestamp }
    }

    static func record(_ offset: Int, overall: Double, classDB: [SoundClass: Double] = [:], dominant: String = "other",
                       base: Date = baseDate, mapVersion: String = "test",
                       labels: [LabelScore] = [LabelScore(label: "speech", confidence: 0.9),
                                               LabelScore(label: "music", confidence: 0.35)]) -> SecondRecord {
        SecondRecord(timestamp: base.addingTimeInterval(TimeInterval(offset)), overallDB: overall, peakDB: overall + 10,
                     classDB: classDB, dominantClass: dominant, confidence: 0.9, topLabel: "speech",
                     topLabelConfidence: 0.9, crestDB: 3, labels: labels, classMapVersion: mapVersion)
    }

    static func sample(_ ts: Int, overall: Double, classDB: [SoundClass: Double] = [:], dominant: String) -> StoredSample {
        StoredSample(ts: ts, overallDB: overall, peakDB: overall + 10, classDB: classDB, dominant: dominant)
    }

    static func readCSV(_ url: URL) throws -> [[String]] {
        // RFC 4180 の引用（"..."、"" は " ）に対応した素朴な読み取り
        let text = try String(contentsOf: url, encoding: .utf8)
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false, i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if quoted {
                if ch == "\"" {
                    let n = text.index(after: i)
                    if n < text.endIndex, text[n] == "\"" { field.append("\""); i = n } else { quoted = false }
                } else { field.append(ch) }
            } else if ch == "\"" { quoted = true }
            else if ch == "," { row.append(field); field = "" }
            else if ch == "\n" { row.append(field); rows.append(row); row = []; field = "" }
            else { field.append(ch) }
            i = text.index(after: i)
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}

/// 再現性のある乱数。
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
