import Foundation

/// 1日単位のCSV（UTF-8）書き出し。Museが道具なしで直接読める正本。
enum CSVExporter {
    static let sampleColumns = [
        "timestamp", "overall_db", "peak_db", "voice_db", "impact_db", "mechanical_db", "other_db",
        "dominant_class", "confidence", "top_label", "top_label_confidence", "crest_db", "schema_version",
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
        try write(sampleColumns, store.sampleRows(from: from, to: to), to: log)
        try write(eventColumns, store.eventRows(from: from, to: to), to: events)
        return [log, events]
    }

    /// 書き出し済みでない過去日（今日を除く）をまとめて書き出す。
    static func exportMissingPastDays(store: Store) {
        let today = TimeFormat.day.string(from: Date())
        for day in store.days() where day < today {
            let f = Config.exportDirectory.appendingPathComponent("sound-log-\(day).csv")
            if !FileManager.default.fileExists(atPath: f.path) { try? export(day: day, store: store) }
        }
    }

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
