import Foundation
import AVFoundation
import SoundAnalysis

/// 検証・運用補助のコマンドライン。
///   MuseListens --analyze <音声ファイル>   1秒レコードとイベントをCSVで標準出力へ（DBには書かない）
///   MuseListens --export <yyyy-MM-dd>      DBからその日のCSVを書き出す
///   MuseListens --ingest <音声ファイル> [開始時刻ISO8601]  解析結果をDBへ書く（検証用。MUSELISTENS_HOMEと併用）
///   MuseListens --state                    状態ファイルを今の時刻で書いて表示
///   MuseListens --labels                   分類器のラベルと4分類への対応を表示
enum CLI {
    static func handle(_ args: [String]) -> Bool {
        guard args.count >= 2 else { return false }
        ClassMap.shared.loadOrInstall()
        switch args[1] {
        case "--analyze" where args.count >= 3:
            do { try analyze(URL(fileURLWithPath: args[2])) } catch { fputs("error: \(error)\n", stderr); exit(1) }
            return true
        case "--export" where args.count >= 3:
            do {
                let store = try Store()
                for u in try CSVExporter.export(day: args[2], store: store) { print(u.path) }
            } catch { fputs("error: \(error)\n", stderr); exit(1) }
            return true
        case "--ingest" where args.count >= 3:
            do {
                let start = args.count >= 4 ? TimeFormat.iso.date(from: args[3]) : nil
                try ingest(URL(fileURLWithPath: args[2]), start: start ?? Date())
            } catch { fputs("error: \(error)\n", stderr); exit(1) }
            return true
        case "--state":
            do {
                let store = try Store()
                let st = StateFile.build(now: Date(), store: store, monitoring: false, status: "CLI", current: nil)
                try st.write()
                print(try String(contentsOf: Config.stateURL, encoding: .utf8))
            } catch { fputs("error: \(error)\n", stderr); exit(1) }
            return true
        case "--labels":
            let req = try! SNClassifySoundRequest(classifierIdentifier: .version1)
            for l in req.knownClassifications.sorted() {
                print("\(l)\t\(ClassMap.shared.map(l)?.rawValue ?? "-")")
            }
            return true
        default:
            return false
        }
    }

    static func ingest(_ url: URL, start: Date) throws {
        let store = try Store()
        let (records, events) = try run(url, start: start)
        records.forEach(store.append)
        events.forEach(store.insert)
        store.flush()
        print("ingested \(records.count) seconds, \(events.count) events into \(Config.databaseURL.path)")
    }

    static func analyze(_ url: URL) throws {
        let (records, events) = try run(url, start: Date(timeIntervalSince1970: 0))
        printReport(records, events)
    }

    static func run(_ url: URL, start: Date) throws -> ([SecondRecord], [SoundEvent]) {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let pipeline = try SoundPipeline(sampleRate: format.sampleRate) { start.addingTimeInterval(TimeInterval($0)) }
        let detector = EventDetector()
        var records: [SecondRecord] = []
        var events: [SoundEvent] = []
        pipeline.onSecond = { r in
            records.append(r)
            events += detector.feed(r)
        }
        let chunk: AVAudioFrameCount = 4800
        while file.framePosition < file.length {
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { break }
            try file.read(into: buf, frameCount: chunk)
            if buf.frameLength == 0 { break }
            if let mono = pipeline.makeMonoCopy(of: buf) { pipeline.process(mono) }
        }
        pipeline.finish()
        events += detector.flush()
        return (records.sorted { $0.timestamp < $1.timestamp }, events)
    }

    static func printReport(_ records: [SecondRecord], _ events: [SoundEvent]) {

        print("second,overall_db,peak_db,voice_db,impact_db,mechanical_db,other_db,dominant_class,confidence,top_label,top_label_confidence,crest_db,labels")
        for r in records {
            func f(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "" }
            print([
                String(r.unixSeconds), f(r.overallDB), f(r.peakDB),
                f(r.classDB[.voice]), f(r.classDB[.impact]), f(r.classDB[.mechanical]), f(r.classDB[.other]),
                r.dominantClass, String(format: "%.2f", r.confidence), r.topLabel,
                String(format: "%.2f", r.topLabelConfidence), f(r.crestDB),
                CSVExporter.escape(SecondRecord.labelsJSON(r.labels)),
            ].joined(separator: ","))
        }
        print("\n# events: start_s,end_s,class,max_db,avg_db")
        for e in events {
            print("\(Int(e.start.timeIntervalSince1970)),\(Int(e.end.timeIntervalSince1970)),\(e.soundClass.rawValue),\(String(format: "%.1f,%.1f", e.maxDB, e.avgDB))")
        }
    }
}
