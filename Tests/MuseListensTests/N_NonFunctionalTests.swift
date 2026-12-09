import Foundation
import Testing
@testable import MuseListens

/// N: 非機能要件
@Suite("N 非機能要件")
struct N_NonFunctionalTests {

    @Test("N1 計算負荷: 60秒ぶんの音声を、実時間の1/6以下（10秒未満）で処理できる")
    func processingIsLightweight() throws {
        let x = TestSupport.noise(seconds: 60, amplitude: 0.02)
        let clock = ContinuousClock()
        let elapsed = try clock.measure { _ = try TestSupport.run(x) }
        #expect(elapsed < .seconds(10), "\(elapsed)")
    }

    @Test("N1 1日分の秒データは、labels 上位5件が毎秒埋まる最悪の場合でも CSV・DB それぞれ約20MB以内")
    func dailyDataSize() throws {
        let dir = TestSupport.tempDir()
        let store = try Store(url: dir.appendingPathComponent("db.sqlite"))
        // 最悪の場合: 長めのラベル名が毎秒5件
        let five = [("typing_computer_keyboard", 0.62), ("speech", 0.41), ("music", 0.33),
                    ("air_conditioner", 0.12), ("orchestra", 0.07)].map { LabelScore(label: $0.0, confidence: $0.1) }
        for s in 0..<3600 {
            store.append(TestSupport.record(s, overall: 55.5, classDB: [.voice: 52.1, .mechanical: 49.9],
                                            dominant: "voice", labels: five))
        }
        store.checkpoint()
        let day = TimeFormat.day.string(from: TestSupport.baseDate)
        let log = try CSVExporter.export(day: day, store: store, to: dir)[0]
        let csv = try FileManager.default.attributesOfItem(atPath: log.path)[.size] as! Int
        let db = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("db.sqlite").path)[.size] as! Int
        print("N1 size: CSV \(csv / 3600) B/row, DB \(db / 3600) B/row")
        #expect(csv * 24 <= 20_000_000, "CSV \(csv * 24) bytes/day")
        #expect(db * 24 <= 22_000_000, "DB \(db * 24) bytes/day")
    }

    /// アプリ本体のソースをすべて読む。
    func appSources() throws -> [(String, String)] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/MuseListens").standardized
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count >= 10)
        return try files.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    @Test("N3 記録はローカルのみ: ネットワーク送信に使うAPIがソースに無い（BGM プレイヤーが NHK のページを読むのだけは例外）")
    func noNetworking() throws {
        let forbidden = ["URLSession", "import Network", "NWConnection", "CFNetwork", "WebSocket", "XMLHttpRequest", "fetch("]
        for (name, src) in try appSources() {
            for f in forbidden { #expect(!src.contains(f), "\(name) に \(f)") }
            // 外部のページを読むのは BGM プレイヤー（WKWebView）だけ。開けるのは NHK のページだけ（F6.6）
            if name != "BGMPlayer.swift" {
                #expect(!src.contains("import WebKit"), "\(name) に import WebKit")
                #expect(!src.contains("URLRequest"), "\(name) に URLRequest")
            }
        }
    }

    @Test("N4 日次ファイルを自動削除しない: ファイル削除のAPIがソースに無い")
    func noDeletion() throws {
        let forbidden = ["removeItem", "trashItem", "unlink(", "DROP TABLE", "DELETE FROM"]
        for (name, src) in try appSources() {
            for f in forbidden { #expect(!src.contains(f), "\(name) に \(f)") }
        }
    }

    @Test("F2.1 生の音声をファイルに書くAPIがソースに無い")
    func noAudioWriting() throws {
        let forbidden = ["AVAudioRecorder", "AVAssetWriter", "forWriting", "AVAudioFile(forWriting"]
        for (name, src) in try appSources() {
            for f in forbidden { #expect(!src.contains(f), "\(name) に \(f)") }
        }
    }

    @Test("N2 スキーマ版を持つ")
    func hasSchemaVersion() {
        #expect(Config.schemaVersion >= 1)
    }
}
