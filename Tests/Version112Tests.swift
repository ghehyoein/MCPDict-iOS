import XCTest
@testable import MCPDictIOS

final class Version112Tests: XCTestCase {
    func testBookPageBoundaryKeepsOneChoiceAndAllDefinitions() {
        var index = LookupBookPages()
        let first = (0..<100).map { ["hz": "字\($0)", "field": "說文", "value": "原文"] }
        index.append(first[...])
        index.append([["hz": "字99", "field": "集韻", "value": "又讀"],
                      ["hz": "字100", "field": "說文", "value": "末字"]][...])
        XCTAssertEqual(index.count, 102)
        XCTAssertEqual(index.characters, (0...100).map { "字\($0)" })
        XCTAssertEqual(index.entries["字99"]?.compactMap { $0["value"] }, ["原文", "又讀"])
    }

    func testAnalysisReuseDoesNotMergeLanguagesReadingsOrNotes() async throws {
        let sorter = PhoneticSorter()
        let rows = (0..<3200).map { i in
            Reading(id: Int64(i), characters: "字", language: i < 1600 ? "甲" : "乙",
                    pronunciation: "ka1\ttu2", note: "註\(i)")
        }
        for initial in [true, false] {
            let start = Date()
            let key = PhoneticKey(revision: 1, tables: 1, character: "字", initial: initial)
            let result = try await sorter.output(rows, tables: [], key: key)
            let count = await sorter.analyzedCount
            print("PHONETIC_BENCH initial=\(initial) readings=\(result.items.count) parsed=\(count) seconds=\(Date().timeIntervalSince(start))")
            XCTAssertEqual(count, 2) // identical configs share analysis, rows remain distinct
            XCTAssertEqual(result.items.count, 6400)
            for sound in ["ka1", "tu2"] {
                let found = result.items.filter { $0.reading.pronunciation == sound }
                XCTAssertEqual(found.map { $0.reading.note }, rows.map(\.note))
                XCTAssertEqual(found.map { $0.reading.language }, rows.map(\.language))
            }
        }
        let fresh = try await sorter.output([], tables: [], key: .init(revision: 2, tables: 1, character: "字", initial: true))
        XCTAssertTrue(fresh.items.isEmpty)
    }

    func testGridAcrossBatchesAndCancellation() async throws {
        let rows = (0..<1300).map { i in
            Reading(id: Int64(i), characters: "中 忠", language: "點\(i % 27)", pronunciation: "a", note: "註\(i)")
        }
        let index = await ResultTableIndex.prepare(rows)
        let expected = ResultTableIndex(rows)
        XCTAssertEqual(index?.cells, expected.cells)
        XCTAssertEqual(index?.languages, expected.languages)
        XCTAssertEqual(index?.characters, ["中", "忠"])
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await ResultTableIndex.prepare(rows)
        }.value
        XCTAssertNil(cancelled)
    }

    func testWordCountsMatchEntriesForMixedArchivesAndEmptyMatches() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WordStore(url: url)
        let a = WordTable(source: .atlas, name: "甲", location: nil, area: "")
        let b = WordTable(source: .atlas, name: "乙", location: nil, area: "")
        let c = WordTable(source: .mcp, name: "乙", location: nil, area: "")
        let rain = ["落雨", "a", "下雨", ""], sun = ["日頭", "b", "太陽", ""]
        try await store.replace(a, rows: [rain, sun])
        try await store.replace(b, rows: [rain, sun])
        try await store.replace(c, rows: [rain, ["落雨", "c", "", ""]])
        let names = [a.id: "甲", b.id: "乙", c.id: "乙"]
        for query in [WordQuery(pointNames: names), WordQuery(text: "雨 a", pointNames: names),
                      WordQuery(pointNames: names, exact: "落雨"), WordQuery(text: "c", pointNames: names),
                      WordQuery(tables: ["甲"], pointNames: names), WordQuery(text: "雪", pointNames: names)] {
            let page = try await store.search(query)
            let map = try await store.search(query, limit: 0)
            XCTAssertEqual(map.counts, Dictionary(grouping: page.entries, by: \.tableID).mapValues(\.count))
        }
        let all = try await store.search(WordQuery(pointNames: names))
        XCTAssertEqual(all.counts, ["甲": 2, "乙": 3])
    }
}
