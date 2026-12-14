import XCTest
@testable import MCPDictIOS

final class DictionaryScaleTests: XCTestCase {
    func testEveryArrangementKeepsAllPointsAndTones() async throws {
        let count = 3306
        var tables = [TablePackage](), rows = [Reading]()
        let tones = ["陰平", "陽平"]
        for i in 0..<count {
            let name = "點\(i)"
            let tone = "{\"1\":[\"55\",\"1\",\"1\",\"\(tones[i % 2])\"]}"
            tables.append(TablePackage(id: name, name: name, fullName: name, atlas: [], dictionary: [],
                                      administrative: [], source: "", sourceCommit: "", recordCount: 1,
                                      size: 0, sha256: "", url: ToneDisplay.previewTable.url, metadata: ["聲調": tone]))
            rows.append(Reading(id: Int64(i), characters: "中 忠", language: name, pronunciation: "ka1\ttu1", note: "註\(i)"))
        }
        let start = Date()
        let byCharacter = CharacterResults.index(rows)
        let groups = try XCTUnwrap(byCharacter["中"])
        XCTAssertEqual(groups.map(\.language), tables.map(\.name))
        let table = await ResultTableIndex.prepare(rows)
        let grid = try XCTUnwrap(table)
        XCTAssertEqual(grid.languages, tables.map(\.name))
        XCTAssertEqual(grid.characters, ["中", "忠"])
        XCTAssertEqual(grid.visibleLanguages(for: ["忠"]), grid.languages)
        XCTAssertEqual(grid.cells["點3305"]?["忠"], [rows[3305]])
        print("SCALE_BENCH list+grid points=\(count) seconds=\(Date().timeIntervalSince(start))")
        let sorter = PhoneticSorter()
        for initial in [true, false] {
            let key = PhoneticKey(revision: 1, tables: 1, character: "中", initial: initial)
            let time = Date()
            let result = try await sorter.output(groups: groups, tables: tables, key: key)
            let parsed = await sorter.analyzedCount
            print("SCALE_BENCH initial=\(initial) rows=\(result.items.count) parsed=\(parsed) seconds=\(Date().timeIntervalSince(time))")
            XCTAssertEqual(parsed, 4)
            XCTAssertEqual(result.items.count, 2 * count)
            XCTAssertEqual(Set(result.items.map(\.id)).count, 2 * count)
            XCTAssertTrue(result.items.allSatisfy {
                $0.tone == tones[Int($0.reading.id) % 2] && $0.reading.note == rows[Int($0.reading.id)].note
            })
        }
    }

    func testContiguousAndInterleavedGroups() {
        let rows = ["甲","甲","甲","乙","甲","丙","乙","甲"].enumerated().map {
            Reading(id: Int64($0.offset), characters: "中 忠 中", language: $0.element, pronunciation: "ka1", note: "註")
        }
        for groups in [PreparedDictionarySearch.groupPronunciations(rows), PreparedDictionarySearch.groupNotes(rows)] {
            XCTAssertEqual(groups.map { $0.map(\.id) }, [[0,1,2,4,7], [3,6], [5]])
        }
        XCTAssertEqual(CharacterResults.index(rows)["中"]?.first?.readings.map(\.id), [0,1,2,4,7])
        XCTAssertEqual(ResultTableIndex(rows).cells["甲"]?["中"]?.map(\.id), [0,1,2,4,7])
    }

    func testSubstringScanAndFallbackWithDifferentSchema() async throws {
        for layout in ["字組, 語言, 讀音, 註釋", "語言, 字組, 註釋, 讀音"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let db = try SQLiteConnection(url: url, readOnly: false)
            _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(\(layout), columnsize=0)")
            XCTAssertEqual(try db.substringSource().contains("langs_content"), layout.hasPrefix("字組"))
            _ = try db.rows("INSERT INTO langs(字組, 語言, 讀音, 註釋) VALUES ('中','甲','tka','文白'),('忠','乙','ka','白文'),('忠','丙','ka','文')")
            let repo = DictionaryRepository()
            try await repo.open(url)
            let selection = (0..<300).map { "點\($0)" } + ["甲","乙"]
            let sounds = try await repo.searchAll("ka", mode: .pronunciation, language: "", languages: selection)
            XCTAssertEqual(sounds.map(\.language), ["乙", "甲"])
            let notes = try await repo.searchAll("文 白", mode: .note, language: "", languages: nil)
            XCTAssertEqual(notes.map(\.language), ["甲", "乙"])
            let single = try await repo.searchAll("ka", mode: .pronunciation, language: "乙", languages: nil)
            XCTAssertEqual(single, Array(sounds.prefix(1)))
        }
    }

    @MainActor func testGridRevisionInvalidation() async {
        let model = AppModel()
        model.results = [Reading(id: 1, characters: "甲", language: "A", pronunciation: "ka1", note: "")]
        let old = model.resultRevision
        let grid = await model.resultGrid(for: old)
        XCTAssertEqual(grid?.characters, ["甲"])
        model.results = []
        let stale = await model.resultGrid(for: old)
        XCTAssertNil(stale)
        let fresh = await model.resultGrid(for: model.resultRevision)
        XCTAssertEqual(fresh?.characters, [])
    }
}
