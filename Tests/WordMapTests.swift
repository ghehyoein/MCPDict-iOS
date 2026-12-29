import XCTest
@testable import MCPDictIOS

final class WordMapTests: XCTestCase {
    func testOnlySubmittedPointsAppearOnMapIncludingZeroMatches() throws {
        let location = TableLocation(longitude: 113, latitude: 23)
        let tables = ["甲", "乙", "丙", "丁"].map {
            WordTable(source: .mcp, name: $0, location: $0 == "丁" ? nil : location, area: "")
        }
        let directory = WordDirectory(tables, reference: [])
        let hits = WordMatches(counts: ["甲": 2, "丙": 4])
        let scope: Set<String> = ["甲", "乙", "丁"]
        func project(_ value: WordMatches, _ show: Bool, _ selected: Set<String>?) -> [DialectPoint] {
            value.mapPoints(in: directory, selected: selected, showUnmatched: show,
                            grouping: .atlas, colors: ["乙": "#FFAA55"])
        }
        let points = project(hits, true, scope)
        XCTAssertEqual(Set(points.map(\.id)), scope.subtracting(["丁"]))
        XCTAssertEqual(points.first { $0.id == "甲" }?.reading, "2")
        let miss = try XCTUnwrap(points.first { $0.id == "乙" })
        XCTAssertEqual(miss.reading, "")
        XCTAssertNotEqual(miss.opensReading, true)
        XCTAssertEqual(miss.color, "#FFAA55")
        XCTAssertEqual(project(hits, false, scope).map(\.id), ["甲"])
        XCTAssertTrue(project(WordMatches(), false, scope).isEmpty)
        XCTAssertEqual(project(WordMatches(), true, scope).count, 2)
        XCTAssertTrue(project(hits, true, []).isEmpty)
        XCTAssertEqual(project(hits, true, nil).count, 3)
    }

    func testNotesUseTheSameScopeAndDeduplicationAsCounts() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let point = TableLocation(longitude: 113, latitude: 23)
        let a = WordTable(source: .mcp, name: "甲", location: point, area: "")
        let b = WordTable(source: .atlas, name: "甲", location: point, area: "")
        let c = WordTable(source: .mcp, name: "乙", location: point, area: "")
        let store = WordStore(url: url)
        let sun = ["日頭", "jit", "太陽\n天體", ""]
        try await store.replace(a, rows: [sun, ["月光", "ŋyt", "月亮", ""]])
        try await store.replace(b, rows: [sun, ["日頭", "jit2", "", ""]])
        try await store.replace(c, rows: [["日頭", "a", "別點", ""]])
        let directory = WordDirectory([a, b, c], reference: [])
        var query = WordQuery(tables: ["甲"], pointNames: directory.pointNames)
        let overview = try await store.search(query, limit: 0, includeMapNotes: true)
        XCTAssertEqual(overview.counts, ["甲": 3])
        XCTAssertTrue(overview.mapNotes.isEmpty)
        query.exact = "日頭"
        let collapsed = try await store.search(query, limit: 0)
        let shown = try await store.search(query, limit: 0, includeMapNotes: true)
        XCTAssertEqual(shown.counts, ["甲": 2])
        XCTAssertEqual(collapsed.counts, shown.counts)
        XCTAssertTrue(collapsed.mapNotes.isEmpty)
        XCTAssertTrue(shown.entries.isEmpty)
        let label = shown.mapPoints(in: directory, selected: query.tables, showUnmatched: true,
                                    grouping: .dictionary, colors: [:]).first
        XCTAssertEqual(label?.reading, "2\n日頭  太陽\n天體")
        XCTAssertEqual(label?.opensReading, true)
        query.text = "太阳"
        let filtered = try await store.search(query, limit: 0, includeMapNotes: true)
        XCTAssertEqual(filtered.counts, ["甲": 1])
        XCTAssertEqual(filtered.mapNotes, shown.mapNotes)
        query.text = "月"
        let zero = try await store.search(query, limit: 0, includeMapNotes: true)
        XCTAssertEqual(zero.total, 0)
        XCTAssertTrue(zero.mapNotes.isEmpty)
    }
}
