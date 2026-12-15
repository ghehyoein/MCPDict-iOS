import XCTest
@testable import MCPDictIOS

final class Version110Tests: XCTestCase {
    func testDenseSearchOrderingAndProjection() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋, columnsize=0)")
        let names = (0..<3306).map { "點\($0)" }
        try db.transaction {
            try db.batch("INSERT INTO langs VALUES ('中 忠', ?, ?, '詞語 例子')") { insert in
                for name in names {
                    for value in ["ka1", "a1", "a2", "ta1"] { try insert([name,value]) }
                }
            }
        }
        let repo = DictionaryRepository()
        try await repo.open(url)
        let ranks = Dictionary(uniqueKeysWithValues: names.reversed().enumerated().map { ($0.element, $0.offset) })
        let start = Date()
        let characters = try await repo.searchAllCharacters("中", language: "", languages: names)
        let ordered = ResultOrdering.sorted(characters, ranks: ranks)
        let groups = CharacterResults.index(ordered)
        print("DENSE_SEARCH rows=\(ordered.count) points=\(names.count) seconds=\(Date().timeIntervalSince(start))")
        XCTAssertEqual(ordered.count, 13224)
        XCTAssertNil(groups["忠"])
        XCTAssertEqual(groups["中"]?.map(\.language), Array(names.reversed()))
        XCTAssertTrue(groups["中"]?.allSatisfy { $0.readings.count == 4 } == true)
        let sounds = try await repo.searchAll("a1", mode: .pronunciation, language: "", languages: names)
        let paged = try await repo.search("a1", mode: .pronunciation, language: "", languages: names, limit: 100)
        XCTAssertEqual(Array(sounds.prefix(100)), paged)
        XCTAssertEqual(sounds.count, 9918)
        XCTAssertTrue(sounds.prefix(names.count).allSatisfy { $0.pronunciation == "a1" })
        let grouped = PreparedDictionarySearch.groupPronunciations(sounds)
        XCTAssertEqual(grouped.count, names.count * 3)
        XCTAssertEqual(grouped.flatMap { $0.map(\.id) }, sounds.map(\.id))
        let notes = try await PreparedDictionarySearch.run(("詞 例", .note, "", names),
            tables: [], range: .all, repository: repo, previous: [], cachedRanks: ranks)
        XCTAssertEqual(notes.characters, ["中", "忠"])
        for character in notes.characters {
            let matches = try XCTUnwrap(notes.groups[character])
            XCTAssertEqual(matches.map(\.language), Array(names.reversed()))
            XCTAssertTrue(matches.allSatisfy { $0.readings.count == 4 && $0.character == character })
        }
        let map = try await repo.mapSearch("中", mode: .character, names: Set(names))
        XCTAssertEqual(map.groups["中"]?.count, names.count)
    }

    func testCancelledStatementDoesNotPoisonNextQuery() async throws {
        let repo = DictionaryRepository()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋)")
        _ = try db.rows("INSERT INTO langs VALUES ('中', '甲', 'tung1', '')")
        try await repo.open(url)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await repo.searchAllCharacters("中", language: "")
        }
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch is CancellationError {}
        let fresh = try await repo.searchAllCharacters("中", language: "")
        XCTAssertEqual(fresh.count, 1)
    }

    func testBookRangeIsAppliedBeforePagination() async throws {
        let rows = try await CharacterReferenceIndex.shared.reverseLookup(field: "全部辭典", input: "天地", offset: 0)
        let hz = try XCTUnwrap(rows.first?["hz"])
        let filtered = try await CharacterReferenceIndex.shared.reverseLookup(field: "全部辭典", input: "天地", offset: 0, allowed: [hz])
        XCTAssertEqual(filtered, rows.filter { $0["hz"] == hz })
    }
}
