import Foundation
import Testing
@testable import MuseListens

/// F1: 音の種類への分離と、種類ごとの大きさの記録
@Suite("F1 音の種類への分離")
struct F1_ClassificationTests {

    @Test("F1.1 記録上の分類は 声・衝撃音・機械/家電音・その他 の4つ")
    func fourClasses() {
        #expect(SoundClass.allCases.map(\.rawValue) == ["voice", "impact", "mechanical", "other"])
    }

    @Test("F1.1 既定の対応表で、代表的なラベルが4分類へ潰れる", arguments: [
        ("speech", SoundClass.voice), ("conversation", .voice), ("laughter", .voice),
        ("door_slam", .impact), ("knock", .impact), ("dishes_pots_pans", .impact),
        ("blender", .mechanical), ("vacuum_cleaner", .mechanical), ("microwave_oven", .mechanical),
        ("rain", .other), ("music", .other), ("bird", .other),
    ])
    func builtInMapping(label: String, expected: SoundClass) {
        let map = ClassMap(fileURL: TestSupport.tempDir().appendingPathComponent("m.json"))
        #expect(map.map(label) == expected)
    }

    @Test("F1.1 silence は分類なし")
    func silenceIsIgnored() {
        let map = ClassMap(fileURL: TestSupport.tempDir().appendingPathComponent("m.json"))
        #expect(map.map("silence") == nil)
    }

    @Test("F1.2 毎秒、全体レベルとピークが記録される（推定dB = dBFS + 100）")
    func overallAndPeakLevels() throws {
        // 振幅0.01の正弦波: RMS = 0.01/√2 → −43.0 dBFS → 57.0 dB、ピーク −40 dBFS → 60.0 dB
        let records = try TestSupport.run(TestSupport.sine(seconds: 3, frequency: 1000, amplitude: 0.01))
        #expect(records.count == 3)
        for r in records {
            #expect(abs(r.overallDB - 57.0) < 0.3)
            #expect(abs(r.peakDB - 60.0) < 0.3)
        }
    }

    @Test("F1.2 種類ごとのレベルは全体レベルを超えない（エネルギーを按分する）")
    func classLevelsAreShares() throws {
        let records = try TestSupport.run(TestSupport.noise(seconds: 4, amplitude: 0.05))
        for r in records {
            for (_, v) in r.classDB where r.dominantClass != "impact" {
                #expect(v <= r.overallDB + 0.05)
            }
        }
    }

    @Test("F1.3 対応表ファイルが無ければ既定の表を書き出す")
    func installsDefaultMap() throws {
        let url = TestSupport.tempDir().appendingPathComponent("class-map.json")
        let map = ClassMap(fileURL: url)
        map.loadOrInstall()
        let file = try JSONDecoder().decode(ClassMapFile.self, from: Data(contentsOf: url))
        #expect(file.version == ClassMapFile.builtIn.version)
        #expect(Set(file.classes.keys) == ["voice", "impact", "mechanical", "other"])
        #expect(map.lastError == nil)
    }

    @Test("F1.3 対応表ファイルを書き換えると、読み直して新しい表で分類する")
    func replacesMapFromFile() throws {
        let url = TestSupport.tempDir().appendingPathComponent("class-map.json")
        let map = ClassMap(fileURL: url)
        map.loadOrInstall()
        #expect(map.map("music") == .other)

        var file = ClassMapFile.builtIn
        file.version = "test-2"
        file.classes["mechanical", default: []].append("music")
        try JSONEncoder().encode(file).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)

        #expect(map.reloadIfChanged())
        #expect(map.version == "test-2")
        #expect(map.map("music") == .mechanical)
    }

    @Test("F1.3 壊れた対応表は読まず、直前の表を使い続けて注意を出す")
    func brokenMapKeepsPrevious() throws {
        let url = TestSupport.tempDir().appendingPathComponent("class-map.json")
        let map = ClassMap(fileURL: url)
        map.loadOrInstall()
        try Data("{ not json".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)

        #expect(!map.reloadIfChanged())
        #expect(map.version == ClassMapFile.builtIn.version)
        #expect(map.map("speech") == .voice)
        #expect(map.lastError != nil)
    }

    @Test("F1.3 未知の分類名は無視され、注意として残る")
    func unknownClassNameIsReported() throws {
        let url = TestSupport.tempDir().appendingPathComponent("class-map.json")
        var file = ClassMapFile.builtIn
        file.classes["cooking"] = ["frying_food"]
        try JSONEncoder().encode(file).write(to: url)
        let map = ClassMap(fileURL: url)
        map.loadOrInstall()
        #expect(map.lastError?.contains("cooking") == true)
    }

    @Test("F1.3 各秒の記録に、使った対応表の版が残る")
    func recordsCarryMapVersion() throws {
        let url = TestSupport.tempDir().appendingPathComponent("class-map.json")
        var file = ClassMapFile.builtIn
        file.version = "trace-me"
        try JSONEncoder().encode(file).write(to: url)
        let map = ClassMap(fileURL: url)
        map.loadOrInstall()
        let records = try TestSupport.run(TestSupport.noise(seconds: 2, amplitude: 0.01), classMap: map)
        #expect(!records.isEmpty)
        #expect(records.allSatisfy { $0.classMapVersion == "trace-me" })
    }

    @Test("F1.4 短く減衰する音（ぶつかる音）は、その秒だけ衝撃音になる")
    func detectsImpact() throws {
        var x = TestSupport.noise(seconds: 6, amplitude: 0.001)
        TestSupport.addBurst(&x, at: 2.3, amplitude: 0.5)
        let records = try TestSupport.run(x)
        let impacts = records.enumerated().filter { $0.element.classDB[.impact] != nil }.map(\.offset)
        #expect(impacts == [2])
        #expect(records[2].dominantClass == "impact")
        #expect((records[2].classDB[.impact] ?? 0) > records[2].overallDB)  // 10msの短時間レベルなので全体より大きい
    }

    @Test("F1.4 持続音は衝撃音にならない")
    func steadyToneIsNotImpact() throws {
        let records = try TestSupport.run(TestSupport.sine(seconds: 4, frequency: 180, amplitude: 0.1))
        #expect(records.allSatisfy { $0.classDB[.impact] == nil })
    }

    @Test("F1.4 音節のように立ち上がりの緩い音は衝撃音にならない（話し声の誤検出防止）")
    func syllablesAreNotImpact() throws {
        let records = try TestSupport.run(TestSupport.syllables(seconds: 5, amplitude: 0.1))
        #expect(records.allSatisfy { $0.classDB[.impact] == nil })
    }
}
