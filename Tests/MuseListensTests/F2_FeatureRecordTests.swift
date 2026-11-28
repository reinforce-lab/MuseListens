import Foundation
import Testing
import SQLite3
@testable import MuseListens

/// F2: 記録は特徴量の時系列データとする
@Suite("F2 特徴量の時系列")
struct F2_FeatureRecordTests {

    @Test("F2.1 生の音声は保存しない: DBの列は数値とラベルだけで、音声を入れる列が無い")
    func noRawAudioColumns() throws {
        let dir = TestSupport.tempDir()
        let store = try Store(url: dir.appendingPathComponent("db.sqlite"))
        store.append(TestSupport.record(0, overall: 60, classDB: [.voice: 60], dominant: "voice"))
        store.flush()

        var db: OpaquePointer?
        #expect(sqlite3_open(dir.appendingPathComponent("db.sqlite").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        for table in ["samples", "events"] {
            var stmt: OpaquePointer?
            sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let type = String(cString: sqlite3_column_text(stmt, 2)).uppercased()
                #expect(["INTEGER", "REAL", "TEXT"].contains(type), "\(table) に \(type) 列がある")
            }
            sqlite3_finalize(stmt)
        }
    }

    @Test("F2.1 パイプラインの出力は1秒ごとの数値の要約だけ（サンプル列を持たない）")
    func recordHasNoSamples() {
        let names = Mirror(reflecting: TestSupport.record(0, overall: 50)).children.compactMap(\.label)
        #expect(Set(names) == ["timestamp", "overallDB", "peakDB", "classDB", "dominantClass", "confidence",
                              "topLabel", "topLabelConfidence", "crestDB", "labels", "classMapVersion"])
    }

    @Test("F2.3 証拠層: 主体が声の秒でも、2位以下のラベル（背景の音楽など）が labels に残る")
    func secondaryLabelsKept() {
        let level = SoundPipeline.LevelStats(date: TestSupport.baseDate, meanSquare: DB.toMeanSquare(60),
                                             peak: 0.1, frameEnergies: Array(repeating: DB.toMeanSquare(60), count: 100))
        let labels: [String: Double] = [
            "speech": 0.92, "music": 0.41, "orchestra": 0.22, "typing_computer_keyboard": 0.18,
            "violin_fiddle": 0.12, "air_conditioner": 0.08, "piano": 0.06, "silence": 0.04,
        ]
        let r = SoundPipeline.makeRecord(level: level, labels: labels, classMap: ClassMap(fileURL: TestSupport.tempDir().appendingPathComponent("m.json")))
        #expect(r.dominantClass == "voice")
        #expect(r.topLabel == "speech")
        // 確からしさの高い順、上限5件
        #expect(r.labels.map(\.label) == ["speech", "music", "orchestra", "typing_computer_keyboard", "violin_fiddle"])
        #expect(r.labels.count == Config.labelsMaxCount)
        #expect(r.labels.allSatisfy { $0.confidence >= Config.labelsMinConfidence })
        #expect(r.labels.first { $0.label == "music" }?.confidence == 0.41)
    }

    @Test("F2.3 証拠層: 下限（0.05）未満のラベルは残さない")
    func lowLabelsDropped() {
        let level = SoundPipeline.LevelStats(date: TestSupport.baseDate, meanSquare: DB.toMeanSquare(40),
                                             peak: 0.01, frameEnergies: Array(repeating: DB.toMeanSquare(40), count: 100))
        let r = SoundPipeline.makeRecord(level: level, labels: ["silence": 0.9, "music": 0.049],
                                         classMap: ClassMap(fileURL: TestSupport.tempDir().appendingPathComponent("m.json")))
        #expect(r.labels == [LabelScore(label: "silence", confidence: 0.9)])
    }

    @Test("F2.2 時間解像度は1秒: N秒の入力からN行、時刻は1秒刻み")
    func oneSecondResolution() throws {
        let records = try TestSupport.run(TestSupport.noise(seconds: 10, amplitude: 0.01))
        #expect(records.count == 10)
        for (a, b) in zip(records, records.dropFirst()) {
            #expect(b.timestamp.timeIntervalSince(a.timestamp) == 1)
        }
    }
}
