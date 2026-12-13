import XCTest
@testable import MCPDictIOS

final class Version108Tests: XCTestCase {
    func testQuotedWordAndIndependentSources() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WordStore(url: url)
        let tsv = "詞語\t音標\t解釋\t拼音\n日頭\tʐɤ²⁴\t\"太陽\n天體\"\t\n"
        let rows = try WordFeed.parseTSV(Data(tsv.utf8))
        XCTAssertEqual(rows, [["日頭", "ʐɤ²⁴", "太陽\n天體", ""]])
        let mcp = WordTable(source: .mcp, name: "息烽", location: nil, area: "")
        let atlas = WordTable(source: .atlas, name: "息烽", location: nil, area: "")
        try await store.replace(mcp, rows: rows)
        try await store.replace(atlas, rows: [["太阳", "", "日头", ""]])
        let result = try await store.search(WordQuery(text: "太阳"), limit: 1)
        XCTAssertEqual(result.entries.count, 1)
        XCTAssertEqual(result.counts, [mcp.id: 1, atlas.id: 1])
        do {
            try await store.replace(mcp, rows: [["invalid"]])
            XCTFail("Expected invalid rows to roll back")
        } catch {}
        try await store.remove([atlas.id])
        let retained = try await store.search(WordQuery(text: "日头"))
        XCTAssertEqual(retained.counts, [mcp.id: 1])
    }

    func testCopyReferencesAndReadingGroups() async throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(UITestFixtures.catalog.tables[0])) as? [String: Any])
        json["metadata"] = ["字表來源": "《甲》", "參考文獻": "《甲》<br>《乙》"]
        let table = try JSONDecoder().decode(TablePackage.self, from: JSONSerialization.data(withJSONObject: json))
        let row = Reading(id: 1, characters: "丐", language: "溫州", pronunciation: "ha", note: "給")
        let output = ReadingCopy.render([row], plain: false, references: true, style: "hidden", pitch: "hidden") { _ in table }
        XCTAssertTrue(output.hasSuffix("《甲》\n《乙》"))
        let input: [String: Any] = ["kind": "arrangement", "byInitial": true, "dialects": [["label":"溫州"]],
                                    "rows": [["language":"溫州","reading":"ha"]]]
        let data = try await NativeAnalysisEngine.run(JSONSerialization.data(withJSONObject: input))
        let items = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(items.first?["group"] as? String, "h")
    }
}
