import Foundation

/// 1日単位のCSV（UTF-8）書き出し。Museが道具なしで直接読める正本。
enum CSVExporter {
    static let sampleColumns = [
        "timestamp", "overall_db", "peak_db", "voice_db", "impact_db", "mechanical_db", "other_db",
        "dominant_class", "confidence", "top_label", "top_label_confidence", "crest_db", "labels", "class_map", "schema_version",
    ]
    static let segmentColumns = ["start", "end", "main_class", "avg_db", "max_db", "duration_s", "schema_version"]
    static let summaryColumns = [
        "date", "item", "seconds", "dominant_seconds", "max_db", "avg_db", "first_at", "last_at", "events", "schema_version",
    ]
    static let eventColumns = ["start", "end", "class", "max_db", "avg_db", "duration_s", "schema_version"]

    /// `day` は "yyyy-MM-dd"（日本時間）。書き出したファイルのURLを返す。
    @discardableResult
    static func export(day: String, store: Store, to dir: URL = Config.exportDirectory) throws -> [URL] {
        guard let (from, to) = TimeFormat.dayRange(day) else {
            throw NSError(domain: "CSVExporter", code: 1, userInfo: [NSLocalizedDescriptionKey: "bad day: \(day)"])
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("sound-log-\(day).csv")
        let events = dir.appendingPathComponent("sound-events-\(day).csv")
        let segments = dir.appendingPathComponent("sound-segments-\(day).csv")
        let summary = dir.appendingPathComponent("sound-summary-\(day).csv")
        try write(sampleColumns, store.sampleRows(from: from, to: to), to: log)
        try write(eventColumns, store.eventRows(from: from, to: to), to: events)

        let samples = store.samples(from: from, to: to)
        let segs = DayAnalysis.segments(samples)
        try write(segmentColumns, segs.map { seg in [
            iso(seg.start), iso(seg.end), seg.mainClass,
            f1(seg.avgDB), f1(seg.maxDB), String(seg.duration), String(Config.schemaVersion),
        ] }, to: segments)

        let stats = DayAnalysis.summary(samples, eventCounts: store.eventCounts(from: from, to: to))
        try write(summaryColumns, stats.map { st in [
            day, st.item, String(st.seconds), st.dominantSeconds.map(String.init) ?? "",
            st.maxDB.map(f1) ?? "", st.avgDB.map(f1) ?? "",
            st.first.map(iso) ?? "", st.last.map(iso) ?? "",
            st.events.map(String.init) ?? "", String(Config.schemaVersion),
        ] }, to: summary)
        return [log, events, segments, summary]
    }

    /// 過去日（今日を除く）のうち、まだ完全に書き出していない日をまとめて書き出す。
    ///
    /// 「完全」とは、要約ファイルがその日の終わりより後に書かれていること。
    /// 日中にメニューから書き出した途中までのファイルは、日が明けたあとに書き直す。
    /// - Returns: 書き出した日の一覧
    @discardableResult
    static func exportMissingPastDays(store: Store, to dir: URL = Config.exportDirectory, now: Date = Date()) -> [String] {
        let today = TimeFormat.day.string(from: now)
        var exported: [String] = []
        for day in store.days() where day < today {
            guard let (_, dayEnd) = TimeFormat.dayRange(day) else { continue }
            let f = dir.appendingPathComponent("sound-summary-\(day).csv")
            let written = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date
            if let written, written.timeIntervalSince1970 >= TimeInterval(dayEnd) { continue }
            if (try? export(day: day, store: store, to: dir)) != nil { exported.append(day) }
        }
        return exported
    }

    static func iso(_ ts: Int) -> String { TimeFormat.iso.string(from: Date(timeIntervalSince1970: TimeInterval(ts))) }
    static func f1(_ v: Double) -> String { String(format: "%.1f", v) }

    static func write(_ header: [String], _ rows: [[String]], to url: URL) throws {
        var s = header.joined(separator: ",") + "\n"
        s.reserveCapacity(rows.count * 110)
        for r in rows { s += r.map(escape).joined(separator: ",") + "\n" }
        try s.write(to: url, atomically: true, encoding: .utf8)
    }

    static func escape(_ v: String) -> String {
        v.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v
    }
}
