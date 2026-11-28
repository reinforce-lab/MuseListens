import Foundation
import AVFoundation
import Accelerate
import SoundAnalysis
import OSLog

/// モノラル音声バッファを受け取り、1秒ごとの特徴量レコードを組み立てる。
///
/// - レベル: 1秒の平均二乗（Leq 1s）、ピーク、10msフレームごとのエネルギー
/// - 分類: SoundAnalysis（1秒窓・0.5秒ずらし）。窓が半分以上かかる秒へ割り当てる
/// - 衝撃音: 10msフレームのクレスト（最大−中央値）で補う
///
/// 生の音声は保持しない。1秒を閉じたら、その秒のサンプルは捨てる。
/// `process` は単一のスレッド（またはシリアルキュー）から呼ぶこと。
final class SoundPipeline: NSObject, SNResultsObserving, @unchecked Sendable {
    let sampleRate: Double
    let monoFormat: AVAudioFormat
    var onSecond: ((SecondRecord) -> Void)?

    private let samplesPerSecond: Int
    private let frameLength: Int
    private let analyzer: SNAudioStreamAnalyzer
    private let dateForSecond: (Int) -> Date
    private let classMap: ClassMap
    private let logger = Logger(subsystem: Config.subsystem, category: "Pipeline")

    // 現在の秒の積算（process のスレッドのみ）
    private var framePosition: AVAudioFramePosition = 0
    private var secondIndex = 0
    private var secondSamples = 0
    private var secondSumSq: Double = 0
    private var secondPeak: Float = 0
    private var frameSumSq: Double = 0
    private var frameCount = 0
    private var frameEnergies: [Double] = []

    // 確定待ち（lock で保護。分類結果は別スレッドから届く）
    struct LevelStats {
        let date: Date
        let meanSquare: Double
        let peak: Double
        let frameEnergies: [Double]
    }
    private let lock = NSLock()
    private var pendingLevels: [Int: LevelStats] = [:]
    private var pendingLabels: [Int: [String: Double]] = [:]
    private var latestWindowStart: Double = -1

    /// - Parameter dateForSecond: 秒の通し番号 → その秒の開始時刻。nil ならその秒を閉じた実時刻から決める（ライブ用）。
    init(sampleRate: Double, classMap: ClassMap = .shared, dateForSecond: ((Int) -> Date)? = nil) throws {
        self.sampleRate = sampleRate
        self.classMap = classMap
        self.monoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        self.samplesPerSecond = Int(sampleRate.rounded())
        self.frameLength = max(1, Int((sampleRate / 100).rounded()))
        self.analyzer = SNAudioStreamAnalyzer(format: monoFormat)
        self.dateForSecond = dateForSecond ?? { _ in
            let t = Date().timeIntervalSince1970 - 1
            return Date(timeIntervalSince1970: t.rounded(.down))
        }
        super.init()

        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: Config.classifierWindow, preferredTimescale: 48_000)
        request.overlapFactor = Config.classifierOverlap
        try analyzer.add(request, withObserver: self)
        frameEnergies.reserveCapacity(100)
    }

    /// 任意チャンネル数のバッファから先頭チャンネルをコピーしてモノラル化する。
    func makeMonoCopy(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let src = buffer.floatChannelData, buffer.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let dst = copy.floatChannelData else { return nil }
        copy.frameLength = buffer.frameLength
        dst[0].update(from: src[0], count: Int(buffer.frameLength))
        return copy
    }

    /// モノラル（monoFormat）のバッファを投入する。
    func process(_ buffer: AVAudioPCMBuffer) {
        guard let ch = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        var i = 0
        while i < n {
            let take = min(n - i, samplesPerSecond - secondSamples)
            var j = 0
            while j < take {
                let ft = min(take - j, frameLength - frameCount)
                let p = ch + i + j
                var ss: Float = 0
                vDSP_svesq(p, 1, &ss, vDSP_Length(ft))
                var pk: Float = 0
                vDSP_maxmgv(p, 1, &pk, vDSP_Length(ft))
                frameSumSq += Double(ss)
                secondSumSq += Double(ss)
                secondPeak = max(secondPeak, pk)
                frameCount += ft
                if frameCount == frameLength {
                    frameEnergies.append(frameSumSq / Double(frameLength))
                    frameSumSq = 0
                    frameCount = 0
                }
                j += ft
            }
            secondSamples += take
            i += take
            if secondSamples == samplesPerSecond { closeSecond() }
        }
        analyzer.analyze(buffer, atAudioFramePosition: framePosition)
        framePosition += AVAudioFramePosition(n)
        emit(finalizeReady(flush: false))
    }

    /// 入力の終わり（ファイル解析の最後）。残りをすべて確定する。
    func finish() {
        analyzer.completeAnalysis()
        emit(finalizeReady(flush: true))
    }

    private func closeSecond() {
        let stats = LevelStats(
            date: dateForSecond(secondIndex),
            meanSquare: secondSumSq / Double(samplesPerSecond),
            peak: Double(secondPeak),
            frameEnergies: frameEnergies
        )
        lock.lock(); pendingLevels[secondIndex] = stats; lock.unlock()
        secondIndex += 1
        secondSamples = 0
        secondSumSq = 0
        secondPeak = 0
        frameEnergies.removeAll(keepingCapacity: true)
    }

    // MARK: SNResultsObserving

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        let s = r.timeRange.start.seconds
        let end = s + r.timeRange.duration.seconds
        var labels: [String: Double] = [:]
        for c in r.classifications where c.confidence >= Config.labelsMinConfidence {
            labels[c.identifier] = c.confidence
        }
        lock.lock()
        let k0 = Int(s.rounded(.down))
        for k in k0...(k0 + 1) {
            let overlap = min(end, Double(k + 1)) - max(s, Double(k))
            guard overlap >= 0.5 else { continue }
            var cur = pendingLabels[k] ?? [:]
            for (id, v) in labels { cur[id] = max(cur[id] ?? 0, v) }
            pendingLabels[k] = cur
        }
        latestWindowStart = max(latestWindowStart, s)
        lock.unlock()
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        logger.error("Classification failed: \(error.localizedDescription, privacy: .public)")
    }

    // MARK: 確定

    private func finalizeReady(flush: Bool) -> [SecondRecord] {
        lock.lock()
        let ready = pendingLevels.keys.sorted().filter { idx in
            flush || latestWindowStart >= Double(idx) + 0.5 || secondIndex - idx > 4
        }
        var out: [SecondRecord] = []
        for idx in ready {
            guard let lv = pendingLevels.removeValue(forKey: idx) else { continue }
            let labels = pendingLabels.removeValue(forKey: idx) ?? [:]
            out.append(Self.makeRecord(level: lv, labels: labels, classMap: classMap))
        }
        // 取り残された分類結果の掃除
        if let minPending = pendingLevels.keys.min() {
            pendingLabels = pendingLabels.filter { $0.key >= minPending }
        } else {
            pendingLabels = pendingLabels.filter { $0.key >= secondIndex }
        }
        lock.unlock()
        return out
    }

    private func emit(_ records: [SecondRecord]) {
        guard let onSecond else { return }
        for r in records { onSecond(r) }
    }

    static func makeRecord(level: LevelStats, labels: [String: Double], classMap: ClassMap) -> SecondRecord {
        let overall = DB.fromMeanSquare(level.meanSquare)
        let peak = DB.fromAmplitude(level.peak)

        // 種類ごとの確からしさ（その種類に属するラベルの最大値）
        var conf: [SoundClass: Double] = [:]
        var top = ("", 0.0)
        for (id, v) in labels {
            if v > top.1 { top = (id, v) }
            guard let c = classMap.map(id) else { continue }
            conf[c] = max(conf[c] ?? 0, v)
        }
        let silenceConf = labels["silence"] ?? 0

        // 10msフレームのクレスト
        let frameDBs = level.frameEnergies.map(DB.fromMeanSquare)
        let sorted = frameDBs.sorted()
        let median = sorted.isEmpty ? overall : sorted[sorted.count / 2]
        let maxFrame = sorted.last ?? overall
        let crest = maxFrame - median

        // 衝撃音らしさ: 30ms以内に急に立ち上がり、80ms後には大きく減衰している
        // （話し声の音節は立ち上がりが緩く、100ms以上続くので、ここで弾く）
        let m = frameDBs.firstIndex(of: maxFrame) ?? 0
        let before = frameDBs[max(0, m - 3)..<m].min() ?? median
        let rise = maxFrame - before
        let after = frameDBs.isEmpty ? maxFrame : frameDBs[min(frameDBs.count - 1, m + 8)]
        let decay = m + 1 < frameDBs.count ? maxFrame - after : Config.impactDecayDB
        let sharp = rise >= Config.impactRiseDB && decay >= Config.impactDecayDB
        let voiceLikely = (conf[.voice] ?? 0) >= 0.7
        let impactByShape = sharp && maxFrame >= Config.impactMinFrameDB
            && crest >= (voiceLikely ? Config.impactCrestDB + 5 : Config.impactCrestDB)
        let impactByLabel = (conf[.impact] ?? 0) >= 0.5 && crest >= Config.impactCrestWithLabelDB
            && maxFrame >= Config.impactMinFrameDB && rise >= Config.impactRiseDB / 2
        let isImpact = impactByShape || impactByLabel

        var classDB: [SoundClass: Double] = [:]
        var classConf: [SoundClass: Double] = [:]

        // 連続音に回すエネルギー：衝撃のフレーム（中央値+10dB超）を除いた平均
        var restMeanSquare = level.meanSquare
        if isImpact {
            classDB[.impact] = maxFrame
            let shapeConf = min(1, max(0, (crest - 10) / 20))
            classConf[.impact] = max(conf[.impact] ?? 0, shapeConf)
            let rest = zip(level.frameEnergies, frameDBs).filter { $0.1 < median + 10 }.map(\.0)
            if !rest.isEmpty { restMeanSquare = rest.reduce(0, +) / Double(rest.count) }
        }

        let continuous: [SoundClass] = [.voice, .mechanical, .other]
        let present = continuous.filter {
            (conf[$0] ?? 0) >= ($0 == .other ? Config.otherPresenceThreshold : Config.classPresenceThreshold)
        }
        var dominant: String
        var dominantConf: Double

        if present.isEmpty {
            if silenceConf >= 0.5 && !isImpact {
                dominant = "silence"; dominantConf = silenceConf
            } else {
                // 何とも言えない音は「その他・環境音」に全量を入れる
                classDB[.other] = DB.fromMeanSquare(restMeanSquare)
                classConf[.other] = conf[.other] ?? 0
                dominant = SoundClass.other.rawValue; dominantConf = conf[.other] ?? 0
            }
        } else {
            // 確からしさの比でエネルギーを按分する（粗い近似）
            let total = present.reduce(0) { $0 + (conf[$1] ?? 0) }
            for c in present {
                let share = (conf[c] ?? 0) / total
                let db = DB.fromMeanSquare(restMeanSquare * share)
                if db > Config.floorDB { classDB[c] = db; classConf[c] = conf[c] }
            }
            let best = present.max { (conf[$0] ?? 0) < (conf[$1] ?? 0) }!
            dominant = best.rawValue; dominantConf = conf[best] ?? 0
        }
        if isImpact {
            dominant = SoundClass.impact.rawValue
            dominantConf = classConf[.impact] ?? 0
        }

        let kept = labels
            .filter { $0.value >= Config.labelsMinConfidence }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(Config.labelsMaxCount)
            .map { LabelScore(label: $0.key, confidence: $0.value) }

        return SecondRecord(
            timestamp: level.date,
            overallDB: overall,
            peakDB: peak,
            classDB: classDB,
            dominantClass: dominant,
            confidence: dominantConf,
            topLabel: top.0,
            topLabelConfidence: top.1,
            crestDB: crest,
            labels: Array(kept),
            classMapVersion: classMap.version
        )
    }
}
