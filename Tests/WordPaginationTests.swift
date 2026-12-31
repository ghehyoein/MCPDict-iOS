import XCTest
@testable import MCPDictIOS

final class WordPaginationTests: XCTestCase {
    func testSourcePagesAndExportPreserveOrderAcrossBoundaries() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WordStore(url: url)
        let table = WordTable(source: .mcp, name: "甲", location: nil, area: "")
        let other = WordTable(source: .mcp, name: "乙", location: nil, area: "")
        let rows = (0..<213).map { ["詞\(212 - $0)", "a", "注\t\($0)", ""] }
        try await store.replace(other, rows: [["別處", "b", "", ""]])
        try await store.replace(table, rows: rows)
        var query = WordQuery(tables: ["甲"], pointNames: [table.id: "甲", other.id: "乙"], sourceOrder: true)
        let first = try await store.search(query, limit: 100)
        XCTAssertEqual(first.counts, ["甲": 213])
        let second = try await store.search(query, offset: 100, limit: 100, afterID: first.entries.last?.id)
        let third = try await store.search(query, offset: 200, limit: 100, afterID: second.entries.last?.id)
        let entries = first.entries + second.entries + third.entries
        XCTAssertEqual(entries.map(\.head), rows.map { $0[0] })
        XCTAssertTrue(entries.allSatisfy { $0.tableID == "甲" })
        let fallback = try await store.search(query, offset: 200, limit: 100)
        XCTAssertEqual(fallback.entries.map(\.id), third.entries.map(\.id))
        let data = try await store.exportWords(query)
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines.count, 214)
        XCTAssertEqual(lines.last, "詞0\ta\t\"注\t212\"\t")
        query.exact = "詞100"
        let filtered = try await store.exportWords(query)
        XCTAssertEqual(String(decoding: filtered, as: UTF8.self), "#詞語\t音標\t解釋\t拼音\n詞100\ta\t\"注\t112\"\t\n")
    }
}
