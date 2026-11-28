import Foundation
import SQLite3
import OSLog

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite（WAL）への保存。ファイルをコピーすればそのままSQLで引ける。
/// すべての操作は内部のシリアルキューで行う。
final class Store: @unchecked Sendable {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "muselistens.store")
    private let logger = Logger(subsystem: Config.subsystem, category: "Store")
    private var pendingSamples: [SecondRecord] = []

    init(url: URL = Config.databaseURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            throw NSError(domain: "Store", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot open \(url.path)"])
        }
        try queue.sync { try migrate() }
    }

    deinit { sqlite3_close(db) }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw NSError(domain: "Store", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private func migrate() throws {
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        try exec("CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);")
        let current = scalarString("SELECT value FROM meta WHERE key='schema_version'").flatMap(Int.init)
        if let current, current != Config.schemaVersion {
            // 互換維持はしない。古い表は消さずに退避する。
            try exec("ALTER TABLE samples RENAME TO samples_v\(current);")
            try exec("ALTER TABLE events RENAME TO events_v\(current);")
            logger.info("Schema v\(current) tables moved aside")
        }
        try exec("""
        CREATE TABLE IF NOT EXISTS samples(
            ts INTEGER PRIMARY KEY,            -- UNIX秒（その秒の開始）
            timestamp TEXT NOT NULL,           -- ISO 8601 +09:00
            overall_db REAL NOT NULL,
            peak_db REAL NOT NULL,
            voice_db REAL, impact_db REAL, mechanical_db REAL, other_db REAL,  -- 該当音なしはNULL
            dominant_class TEXT NOT NULL,
            confidence REAL NOT NULL,
            top_label TEXT,
            top_label_confidence REAL,
            crest_db REAL,
            labels TEXT,                       -- 分類器ラベル上位5件(JSON: [["speech",0.92],["music",0.41]])
            class_map TEXT,                    -- 分類に使った対応表の版
            schema_version INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS events(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            start_ts INTEGER NOT NULL, end_ts INTEGER NOT NULL,
            start TEXT NOT NULL, end TEXT NOT NULL,
            class TEXT NOT NULL,
            max_db REAL NOT NULL, avg_db REAL NOT NULL,
            duration_s REAL NOT NULL,
            schema_version INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS events_start ON events(start_ts);
        INSERT OR REPLACE INTO meta(key, value) VALUES('schema_version', '\(Config.schemaVersion)');
        """)
    }

    private func scalarString(_ sql: String) -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: c)
    }

    // MARK: 書き込み

    /// 1秒レコードを溜め、10件ごとにまとめて書く。
    func append(_ r: SecondRecord) {
        queue.async {
            self.pendingSamples.append(r)
            if self.pendingSamples.count >= 10 { self.flushSamplesLocked() }
        }
    }

    func flush() { queue.sync { flushSamplesLocked() } }

    /// 溜めている行を書き、WAL の中身を本体ファイルへ反映する（PASSIVE: 読み手・書き手を待たせない）。
    /// これを定期的に呼ぶと、本体ファイルだけをコピーしても、ほぼ最新の記録が読める。
    @discardableResult
    func checkpoint() -> Bool {
        queue.sync {
            flushSamplesLocked()
            return sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil) == SQLITE_OK
        }
    }

    private func flushSamplesLocked() {
        guard !pendingSamples.isEmpty else { return }
        let sql = """
        INSERT OR REPLACE INTO samples(ts,timestamp,overall_db,peak_db,voice_db,impact_db,mechanical_db,other_db,
            dominant_class,confidence,top_label,top_label_confidence,crest_db,labels,class_map,schema_version)
        VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        try? exec("BEGIN")
        for r in pendingSamples {
            sqlite3_bind_int64(stmt, 1, Int64(r.unixSeconds))
            bindText(stmt, 2, TimeFormat.iso.string(from: r.timestamp))
            sqlite3_bind_double(stmt, 3, r.overallDB)
            sqlite3_bind_double(stmt, 4, r.peakDB)
            for (i, c) in [SoundClass.voice, .impact, .mechanical, .other].enumerated() {
                if let v = r.classDB[c] { sqlite3_bind_double(stmt, Int32(5 + i), v) } else { sqlite3_bind_null(stmt, Int32(5 + i)) }
            }
            bindText(stmt, 9, r.dominantClass)
            sqlite3_bind_double(stmt, 10, r.confidence)
            bindText(stmt, 11, r.topLabel)
            sqlite3_bind_double(stmt, 12, r.topLabelConfidence)
            sqlite3_bind_double(stmt, 13, r.crestDB)
            bindText(stmt, 14, SecondRecord.labelsJSON(r.labels))
            bindText(stmt, 15, r.classMapVersion)
            sqlite3_bind_int(stmt, 16, Int32(Config.schemaVersion))
            if sqlite3_step(stmt) != SQLITE_DONE {
                logger.error("insert failed: \(String(cString: sqlite3_errmsg(self.db)), privacy: .public)")
            }
            sqlite3_reset(stmt)
        }
        try? exec("COMMIT")
        pendingSamples.removeAll(keepingCapacity: true)
    }

    func insert(_ e: SoundEvent) {
        queue.async {
            let sql = "INSERT INTO events(start_ts,end_ts,start,end,class,max_db,avg_db,duration_s,schema_version) VALUES(?,?,?,?,?,?,?,?,?)"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(self.db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(e.start.timeIntervalSince1970))
            sqlite3_bind_int64(stmt, 2, Int64(e.end.timeIntervalSince1970))
            self.bindText(stmt, 3, TimeFormat.iso.string(from: e.start))
            self.bindText(stmt, 4, TimeFormat.iso.string(from: e.end))
            self.bindText(stmt, 5, e.soundClass.rawValue)
            sqlite3_bind_double(stmt, 6, e.maxDB)
            sqlite3_bind_double(stmt, 7, e.avgDB)
            sqlite3_bind_double(stmt, 8, e.duration)
            sqlite3_bind_int(stmt, 9, Int32(Config.schemaVersion))
            sqlite3_step(stmt)
        }
    }

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ s: String) {
        sqlite3_bind_text(stmt, idx, s, -1, SQLITE_TRANSIENT)
    }

    // MARK: 読み出し

    /// 指定範囲の行を、CSVの1行ずつ（列順はCSVExporter.sampleColumns）で返す。
    func sampleRows(from: Int, to: Int) -> [[String]] {
        queue.sync {
            flushSamplesLocked()
            return rows("""
            SELECT timestamp,overall_db,peak_db,voice_db,impact_db,mechanical_db,other_db,dominant_class,confidence,
                   top_label,top_label_confidence,crest_db,labels,class_map,schema_version
            FROM samples WHERE ts >= \(from) AND ts < \(to) ORDER BY ts
            """, decimals: [1: 1, 2: 1, 3: 1, 4: 1, 5: 1, 6: 1, 8: 2, 10: 2, 11: 1])
        }
    }

    func eventRows(from: Int, to: Int) -> [[String]] {
        queue.sync {
            rows("""
            SELECT start,end,class,max_db,avg_db,duration_s,schema_version
            FROM events WHERE start_ts >= \(from) AND start_ts < \(to) ORDER BY start_ts
            """, decimals: [3: 1, 4: 1, 5: 0])
        }
    }

    func recentEvents(since: Int, limit: Int = 20) -> [SoundEvent] {
        queue.sync {
            rows("SELECT start_ts,end_ts,class,max_db,avg_db FROM events WHERE end_ts >= \(since) ORDER BY start_ts DESC LIMIT \(limit)",
                 decimals: [:]).compactMap { r in
                guard let s = Double(r[0]), let e = Double(r[1]), let c = SoundClass(rawValue: r[2]),
                      let mx = Double(r[3]), let av = Double(r[4]) else { return nil }
                return SoundEvent(start: Date(timeIntervalSince1970: s), end: Date(timeIntervalSince1970: e),
                                  soundClass: c, maxDB: mx, avgDB: av)
            }
        }
    }

    /// 要約・区間・状態ファイル用の、数値で持った1秒レコード。
    func samples(from: Int, to: Int) -> [StoredSample] {
        queue.sync {
            flushSamplesLocked()
            let sql = """
            SELECT ts,overall_db,peak_db,voice_db,impact_db,mechanical_db,other_db,dominant_class
            FROM samples WHERE ts >= \(from) AND ts < \(to) ORDER BY ts
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [StoredSample] = []
            let classes: [SoundClass] = [.voice, .impact, .mechanical, .other]
            while sqlite3_step(stmt) == SQLITE_ROW {
                var cd: [SoundClass: Double] = [:]
                for (i, c) in classes.enumerated() where sqlite3_column_type(stmt, Int32(3 + i)) != SQLITE_NULL {
                    cd[c] = sqlite3_column_double(stmt, Int32(3 + i))
                }
                out.append(StoredSample(
                    ts: Int(sqlite3_column_int64(stmt, 0)),
                    overallDB: sqlite3_column_double(stmt, 1),
                    peakDB: sqlite3_column_double(stmt, 2),
                    classDB: cd,
                    dominant: String(cString: sqlite3_column_text(stmt, 7))
                ))
            }
            return out
        }
    }

    /// 種類ごとのイベント件数。
    func eventCounts(from: Int, to: Int) -> [String: Int] {
        queue.sync {
            var out: [String: Int] = [:]
            for r in rows("SELECT class, count(*) FROM events WHERE start_ts >= \(from) AND start_ts < \(to) GROUP BY class", decimals: [:]) {
                out[r[0]] = Int(r[1]) ?? 0
            }
            return out
        }
    }

    func days() -> [String] {
        queue.sync {
            flushSamplesLocked()
            return rows("SELECT DISTINCT substr(timestamp,1,10) FROM samples ORDER BY 1", decimals: [:]).map { $0[0] }
        }
    }

    private func rows(_ sql: String, decimals: [Int: Int]) -> [[String]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [[String]] = []
        let n = sqlite3_column_count(stmt)
        while sqlite3_step(stmt) == SQLITE_ROW {
            var row: [String] = []
            for i in 0..<n {
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_NULL: row.append("")
                case SQLITE_FLOAT:
                    let v = sqlite3_column_double(stmt, i)
                    let d = decimals[Int(i)] ?? 3
                    row.append(String(format: "%.\(d)f", v))
                default: row.append(String(cString: sqlite3_column_text(stmt, i)))
                }
            }
            out.append(row)
        }
        return out
    }
}
