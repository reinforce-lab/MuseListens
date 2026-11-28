import Foundation
import Testing
import SQLite3
@testable import MuseListens

/// D: Muse向けのデータ形式
@Suite("D データ形式")
struct D_DataFormatTests {
    let day = TimeFormat.day.string(from: TestSupport.baseDate)

    /// 07:38 から: 声10秒 → 衝撃1秒 → 声5秒 →（記録の途切れ）→ 機械音6秒
    func exported() throws -> (dir: URL, files: [URL]) {
        let dir = TestSupport.tempDir()
        let store = try Store(url: dir.appendingPathComponent("db.sqlite"))
        let t0 = 7 * 3600 + 38 * 60
        for s in 0..<10 { store.append(TestSupport.record(t0 + s, overall: 60, classDB: [.voice: 60], dominant: "voice")) }
        store.append(TestSupport.record(t0 + 10, overall: 70, classDB: [.voice: 58, .impact: 88], dominant: "impact"))
        for s in 11..<16 { store.append(TestSupport.record(t0 + s, overall: 61, classDB: [.voice: 61], dominant: "voice")) }
        for s in 100..<106 { store.append(TestSupport.record(t0 + s, overall: 55, classDB: [.mechanical: 55], dominant: "mechanical")) }
        store.flush()
        for e in [SoundEvent(start: TestSupport.baseDate.addingTimeInterval(TimeInterval(t0 + 10)),
                             end: TestSupport.baseDate.addingTimeInterval(TimeInterval(t0 + 11)),
                             soundClass: .impact, maxDB: 88, avgDB: 88)] { store.insert(e) }
        let files = try CSVExporter.export(day: day, store: store, to: dir.appendingPathComponent("exports"))
        return (dir, files)
    }

    @Test("D1 秒データCSVのファイル名は sound-log-YYYY-MM-DD.csv")
    func logFileName() throws {
        #expect(try exported().files.map(\.lastPathComponent).contains("sound-log-\(day).csv"))
    }

    @Test("D1 秒データCSVは要件の列をすべて含む")
    func logColumns() throws {
        let rows = try TestSupport.readCSV(exported().files[0])
        let required = ["timestamp", "overall_db", "peak_db", "voice_db", "impact_db", "mechanical_db", "other_db",
                        "dominant_class", "confidence", "schema_version"]
        #expect(Set(required).isSubset(of: Set(rows[0])))
        #expect(rows.count == 1 + 22)
    }

    @Test("D1 labels 列は分類器の上位ラベルの JSON 配列（CSV では引用符で囲む）")
    func labelsColumnInCSV() throws {
        let rows = try TestSupport.readCSV(exported().files[0])
        let i = try #require(rows[0].firstIndex(of: "labels"))
        #expect(rows.dropFirst().allSatisfy { $0.count == rows[0].count })
        #expect(rows[1][i] == #"[["speech",0.90],["music",0.35]]"#)
        let parsed = try JSONDecoder().decode([LabelScore].self, from: Data(rows[1][i].utf8))
        #expect(parsed == [LabelScore(label: "speech", confidence: 0.9), LabelScore(label: "music", confidence: 0.35)])
    }

    @Test("D1 timestamp は ISO 8601（オフセット付き）")
    func logTimestamps() throws {
        let rows = try TestSupport.readCSV(exported().files[0])
        let i = rows[0].firstIndex(of: "timestamp")!
        for r in rows.dropFirst() {
            #expect(r[i].wholeMatch(of: #/\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(Z|[+-]\d\d:\d\d)/#) != nil, "\(r[i])")
        }
    }

    @Test("D1 該当音がない秒の種類別レベルは空欄")
    func absentClassIsEmpty() throws {
        let rows = try TestSupport.readCSV(exported().files[0])
        let first = Dictionary(uniqueKeysWithValues: zip(rows[0], rows[1]))
        #expect(first["voice_db"] == "60.0")
        #expect(first["impact_db"] == "")
        #expect(first["mechanical_db"] == "")
        #expect(first["other_db"] == "")
    }

    @Test("D1/N2 すべての行に schema_version が入る")
    func schemaVersionInEveryRow() throws {
        for url in try exported().files {
            let rows = try TestSupport.readCSV(url)
            let i = rows[0].firstIndex(of: "schema_version")!
            #expect(rows.dropFirst().allSatisfy { $0[i] == String(Config.schemaVersion) }, "\(url.lastPathComponent)")
        }
    }

    @Test("D2 区間CSVは start, end, main_class, avg_db, max_db を含む")
    func segmentColumns() throws {
        let url = try exported().files.first { $0.lastPathComponent == "sound-segments-\(day).csv" }!
        #expect(Set(["start", "end", "main_class", "avg_db", "max_db"]).isSubset(of: Set(try TestSupport.readCSV(url)[0])))
    }

    @Test("D2 同じ種類の連続を1区間にまとめ、短い割り込みは吸収し、記録の途切れでは切る")
    func segmentMerging() {
        let t0 = 1000
        var s: [StoredSample] = []
        for i in 0..<10 { s.append(TestSupport.sample(t0 + i, overall: 60, dominant: "voice")) }
        s.append(TestSupport.sample(t0 + 10, overall: 70, dominant: "impact"))
        for i in 11..<16 { s.append(TestSupport.sample(t0 + i, overall: 60, dominant: "voice")) }
        for i in 100..<106 { s.append(TestSupport.sample(t0 + i, overall: 55, dominant: "mechanical")) }

        let segs = DayAnalysis.segments(s)
        #expect(segs.map(\.mainClass) == ["voice", "mechanical"])
        #expect(segs[0].start == t0 && segs[0].end == t0 + 16)
        #expect(segs[0].maxDB == 70)
        #expect(segs[1].start == t0 + 100 && segs[1].duration == 6)
    }

    @Test("D3 日次要約は recorded / activity / 4分類 / silence の行を持つ")
    func summaryItems() throws {
        let url = try exported().files.first { $0.lastPathComponent == "sound-summary-\(day).csv" }!
        let rows = try TestSupport.readCSV(url)
        let item = rows[0].firstIndex(of: "item")!
        #expect(rows.dropFirst().map { $0[item] } == ["recorded", "activity", "voice", "impact", "mechanical", "other", "silence"])
        for col in ["seconds", "max_db", "first_at", "last_at"] { #expect(rows[0].contains(col)) }
    }

    @Test("D3 種類ごとの合計時間・最大レベルと、最初と最後の生活音の時刻")
    func summaryValues() throws {
        let url = try exported().files.first { $0.lastPathComponent == "sound-summary-\(day).csv" }!
        let rows = try TestSupport.readCSV(url)
        func row(_ name: String) -> [String: String] {
            Dictionary(uniqueKeysWithValues: zip(rows[0], rows.first { $0[1] == name }!))
        }
        #expect(row("recorded")["seconds"] == "22")
        #expect(row("voice")["seconds"] == "16")       // 衝撃の秒にも声は鳴っている
        #expect(row("voice")["dominant_seconds"] == "15")
        #expect(row("impact")["max_db"] == "88.0")
        #expect(row("impact")["events"] == "1")
        #expect(row("activity")["first_at"]!.contains("T07:38:00"))
        #expect(row("activity")["last_at"]!.contains("T07:39:45"))  // 機械音55dB（50dB以上）も生活音
    }

    @Test("D4 内部DBはSQLiteで、コピーしてそのままSQLで引ける")
    func sqliteIsReadable() throws {
        let (dir, _) = try exported()
        let copy = dir.appendingPathComponent("copy.sqlite")
        try FileManager.default.copyItem(at: dir.appendingPathComponent("db.sqlite"), to: copy)
        // WALの中身も含めて読めるよう、元ファイル群ごとコピーする
        for ext in ["-wal", "-shm"] {
            let src = dir.appendingPathComponent("db.sqlite\(ext)")
            if FileManager.default.fileExists(atPath: src.path) {
                try FileManager.default.copyItem(at: src, to: dir.appendingPathComponent("copy.sqlite\(ext)"))
            }
        }
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT count(*), (SELECT value FROM meta WHERE key='schema_version') FROM samples", -1, &stmt, nil)
        #expect(sqlite3_step(stmt) == SQLITE_ROW)
        #expect(sqlite3_column_int(stmt, 0) == 22)
        #expect(String(cString: sqlite3_column_text(stmt, 1)) == String(Config.schemaVersion))
        sqlite3_finalize(stmt)
    }

    @Test("D4 labels 列は DB にも JSON 文字列で入り、SQLite の json 関数で引ける")
    func labelsColumnInDB() throws {
        let dir = TestSupport.tempDir()
        let store = try Store(url: dir.appendingPathComponent("db.sqlite"))
        store.append(TestSupport.record(0, overall: 60, classDB: [.voice: 60], dominant: "voice"))
        store.flush()

        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("db.sqlite").path, &db)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, """
            SELECT json_extract(j.value,'$[1]') FROM samples, json_each(samples.labels) AS j
            WHERE json_extract(j.value,'$[0]') = 'music'
            """, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        #expect(sqlite3_step(stmt) == SQLITE_ROW)
        #expect(sqlite3_column_double(stmt, 0) == 0.35)
    }

    @Test("D4.2 1分ごとのチェックポイントのあとは、本体ファイルだけをコピーしても記録が読める")
    func mainFileAloneIsReadableAfterCheckpoint() throws {
        let dir = TestSupport.tempDir()
        let store = try Store(url: dir.appendingPathComponent("db.sqlite"))
        for s in 0..<30 { store.append(TestSupport.record(s, overall: 50, dominant: "other")) }
        #expect(store.checkpoint())

        // WAL・SHM を持たずに、本体だけをコピーする
        let copy = dir.appendingPathComponent("main-only.sqlite")
        try FileManager.default.copyItem(at: dir.appendingPathComponent("db.sqlite"), to: copy)

        // FOR-MUSE.md に書いた2通りの開き方: 普通に開く／immutable=1 で開く
        // （WAL モードのファイルは、-shm を作れない読み取り専用の開き方では開けない）
        for (uri, flags) in [(copy.path, SQLITE_OPEN_READWRITE),
                             ("file:\(copy.path)?immutable=1", SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)] {
            var db: OpaquePointer?
            #expect(sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK)
            var stmt: OpaquePointer?
            sqlite3_prepare_v2(db, "SELECT count(*) FROM samples", -1, &stmt, nil)
            #expect(sqlite3_step(stmt) == SQLITE_ROW, "\(uri)")
            #expect(sqlite3_column_int(stmt, 0) == 30, "\(uri)")
            sqlite3_finalize(stmt)
            sqlite3_close(db)
        }
    }

    @Test("D4/N2 スキーマ版が変わったら、古い表は消さずに退避して新しい表を作る")
    func schemaMigrationMovesOldTablesAside() throws {
        let url = TestSupport.tempDir().appendingPathComponent("db.sqlite")
        var db: OpaquePointer?
        sqlite3_open(url.path, &db)
        sqlite3_exec(db, """
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            INSERT INTO meta VALUES('schema_version','1');
            CREATE TABLE samples(ts INTEGER PRIMARY KEY, old_col REAL);
            INSERT INTO samples VALUES(1, 1.0);
            CREATE TABLE events(id INTEGER PRIMARY KEY);
            """, nil, nil, nil)
        sqlite3_close(db)

        _ = try Store(url: url)
        try expectMovedAside(url, from: 1)
    }

    @Test("D4/N2 v2 から v3 へ: 旧 samples は samples_v2 に退避され、新しい表には labels 列がある")
    func migrationFromV2() throws {
        let url = TestSupport.tempDir().appendingPathComponent("db.sqlite")
        var db: OpaquePointer?
        sqlite3_open(url.path, &db)
        sqlite3_exec(db, """
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            INSERT INTO meta VALUES('schema_version','2');
            CREATE TABLE samples(ts INTEGER PRIMARY KEY, top_label TEXT);
            INSERT INTO samples VALUES(1, 'speech');
            CREATE TABLE events(id INTEGER PRIMARY KEY);
            """, nil, nil, nil)
        sqlite3_close(db)

        _ = try Store(url: url)
        try expectMovedAside(url, from: 2)

        sqlite3_open(url.path, &db)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        var cols: [String] = []
        sqlite3_prepare_v2(db, "PRAGMA table_info(samples)", -1, &stmt, nil)
        while sqlite3_step(stmt) == SQLITE_ROW { cols.append(String(cString: sqlite3_column_text(stmt, 1))) }
        sqlite3_finalize(stmt)
        #expect(cols.contains("labels"))
        sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key='schema_version'", -1, &stmt, nil)
        #expect(sqlite3_step(stmt) == SQLITE_ROW && String(cString: sqlite3_column_text(stmt, 0)) == "3")
        sqlite3_finalize(stmt)
    }

    private func expectMovedAside(_ url: URL, from version: Int) throws {
        var db: OpaquePointer?

        sqlite3_open(url.path, &db)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT count(*) FROM samples_v\(version)", -1, &stmt, nil)
        #expect(sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int(stmt, 0) == 1)
        sqlite3_finalize(stmt)
        sqlite3_prepare_v2(db, "SELECT count(*) FROM samples", -1, &stmt, nil)
        #expect(sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int(stmt, 0) == 0)
        sqlite3_finalize(stmt)
    }

    @Test("D5 イベント: 閾値を最短時間以上超えた区間だけを残し、短い途切れはつなぐ")
    func eventDetection() {
        let d = EventDetector()
        var events: [SoundEvent] = []
        // 声 60dB: 0〜3秒、1秒途切れ、5〜6秒 → 1区間（途切れ許容2秒）
        for t in [0, 1, 2, 3, 5, 6] { events += d.feed(TestSupport.record(t, overall: 60, classDB: [.voice: 60], dominant: "voice")) }
        // 声 60dB: 20秒だけ（最短2秒に満たない）→ 捨てる
        events += d.feed(TestSupport.record(20, overall: 60, classDB: [.voice: 60], dominant: "voice"))
        // 声 50dB（閾値55未満）→ 対象外
        for t in 30..<35 { events += d.feed(TestSupport.record(t, overall: 50, classDB: [.voice: 50], dominant: "voice")) }
        events += d.flush()
        #expect(events.count == 1)
        #expect(events.first?.soundClass == .voice)
        #expect(events.first?.duration == 7)
    }
}

/// D6: 日次CSVの書き出しのタイミング
@Suite("D6 日次CSVの書き出し")
struct D6_DailyExportTests {
    let day = TimeFormat.day.string(from: TestSupport.baseDate)

    func storeWithOneDay() throws -> (Store, URL) {
        let dir = TestSupport.tempDir()
        let store = try Store(url: dir.appendingPathComponent("db.sqlite"))
        for s in 0..<5 { store.append(TestSupport.record(8 * 3600 + s, overall: 60, classDB: [.voice: 60], dominant: "voice")) }
        store.flush()
        return (store, dir.appendingPathComponent("exports"))
    }

    var nextMorning: Date { TestSupport.baseDate.addingTimeInterval(86_400 + 3600) }

    @Test("D6.1 過去日は自動で4種類のCSVを書き出す")
    func exportsPastDay() throws {
        let (store, dir) = try storeWithOneDay()
        #expect(CSVExporter.exportMissingPastDays(store: store, to: dir, now: nextMorning) == [day])
        for prefix in ["sound-log", "sound-events", "sound-segments", "sound-summary"] {
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(prefix)-\(day).csv").path), "\(prefix)")
        }
    }

    @Test("D6.1 今日の分は自動では書き出さない（日が終わっていないため）")
    func skipsToday() throws {
        let (store, dir) = try storeWithOneDay()
        let sameDay = TestSupport.baseDate.addingTimeInterval(20 * 3600)
        #expect(CSVExporter.exportMissingPastDays(store: store, to: dir, now: sameDay).isEmpty)
    }

    @Test("D6.2 日中に手動で書き出した途中のファイルは、日が明けたら書き直す")
    func rewritesPartialExport() throws {
        let (store, dir) = try storeWithOneDay()
        try CSVExporter.export(day: day, store: store, to: dir)
        let summary = dir.appendingPathComponent("sound-summary-\(day).csv")
        // 日中（その日の12時）に書いたことにする
        try FileManager.default.setAttributes([.modificationDate: TestSupport.baseDate.addingTimeInterval(12 * 3600)],
                                              ofItemAtPath: summary.path)
        // その後に記録が増えた
        for s in 0..<3 { store.append(TestSupport.record(20 * 3600 + s, overall: 62, classDB: [.voice: 62], dominant: "voice")) }
        store.flush()

        #expect(CSVExporter.exportMissingPastDays(store: store, to: dir, now: nextMorning) == [day])
        let rows = try TestSupport.readCSV(dir.appendingPathComponent("sound-log-\(day).csv"))
        #expect(rows.count == 1 + 8)
    }

    @Test("D6.2 日が明けてから書いた完全なファイルは、書き直さない")
    func keepsCompleteExport() throws {
        let (store, dir) = try storeWithOneDay()
        #expect(CSVExporter.exportMissingPastDays(store: store, to: dir, now: nextMorning) == [day])
        // 翌朝に書いた、という時刻にそろえる（テスト実行日に左右されないように）
        try FileManager.default.setAttributes([.modificationDate: nextMorning],
                                              ofItemAtPath: dir.appendingPathComponent("sound-summary-\(day).csv").path)
        #expect(CSVExporter.exportMissingPastDays(store: store, to: dir, now: nextMorning).isEmpty)
    }
}
