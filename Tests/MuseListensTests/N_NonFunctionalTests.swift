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

    @Test("N1 1日分の秒データCSVは数MB級に収まる（1行あたり約120バイト以下）")
    func dailyCSVSize() throws {
        let dir = TestSupport.tempDir()
        let store = try Store(url: dir.appendingPathComponent("db.sqlite"))
        for s in 0..<3600 {
            store.append(TestSupport.record(s, overall: 55.5, classDB: [.voice: 52.1, .mechanical: 49.9], dominant: "voice"))
        }
        store.flush()
        let day = TimeFormat.day.string(from: TestSupport.baseDate)
        let log = try CSVExporter.export(day: day, store: store, to: dir)[0]
        let bytes = try FileManager.default.attributesOfItem(atPath: log.path)[.size] as! Int
        #expect(bytes / 3600 <= 120)
        #expect(bytes * 24 < 12_000_000)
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

    @Test("N3 記録はローカルのみ: ネットワーク送信に使うAPIがソースに無い")
    func noNetworking() throws {
        let forbidden = ["URLSession", "URLRequest", "import Network", "NWConnection", "CFNetwork", "WebSocket"]
        for (name, src) in try appSources() {
            for f in forbidden { #expect(!src.contains(f), "\(name) に \(f)") }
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
