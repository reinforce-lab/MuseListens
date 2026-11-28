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
                              "topLabel", "topLabelConfidence", "crestDB", "classMapVersion"])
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
