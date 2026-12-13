import XCTest
@testable import MCPDictIOS

final class Version108Tests: XCTestCase {
    func testQuotedWordUnionAndIndependentStorage() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WordStore(url: url)
        let tsv = "詞語\t音標\t解釋\t拼音\n日頭\tʐɤ²⁴\t\"太陽\n天體\"\t\n"
        let rows = try WordFeed.parseTSV(Data(tsv.utf8))
        XCTAssertEqual(rows, [["日頭", "ʐɤ²⁴", "太陽\n天體", ""]])
        let mcp = WordTable(source: .mcp, name: "息烽", location: nil, area: "")
        let atlas = WordTable(source: .atlas, name: "息烽", location: nil, area: "")
        try await store.replace(mcp, rows: rows)
        try await store.replace(atlas, rows: rows + [["太阳", "", "日头", ""]])
        let result = try await store.search(WordQuery(text: "太阳"), limit: 1)
        XCTAssertEqual(result.entries.count, 1)
        XCTAssertEqual(result.counts, ["息烽": 2])
        let second = try await store.search(WordQuery(text: "太阳"), offset: 1, limit: 1)
        XCTAssertEqual(second.entries.count, 1)
        XCTAssertNotEqual(second.entries.first?.id, result.entries.first?.id)
        let empty = try await store.search(WordQuery(tables: []))
        XCTAssertEqual(empty.total, 0)
        let onMap = try await store.search(WordQuery(tables: ["息烽"], exact: "日頭"), limit: 0)
        XCTAssertEqual(onMap.counts, ["息烽": 1])
        do {
            try await store.replace(mcp, rows: [["invalid"]])
            XCTFail("Expected invalid rows to roll back")
        } catch {}
        try await store.remove([atlas.id])
        let retained = try await store.search(WordQuery(text: "日头"))
        XCTAssertEqual(retained.counts, ["息烽": 1])
    }

    func testAliasesAndSeparateColocatedPoints() {
        let site = TableLocation(longitude: 113.26, latitude: 23.13)
        let a = WordTable(source: .mcp, name: "廣州", location: site, area: "")
        let b = WordTable(source: .atlas, name: "廣州白話", location: nil, area: "")
        let c = WordTable(source: .atlas, name: "其他", location: site, area: "")
        let directory = WordDirectory([a,b,c], reference: [])
        XCTAssertEqual(directory.packages.count, 2)
        XCTAssertEqual(directory.archives["廣州"]?.count, 2)
        XCTAssertEqual(directory.byName["廣州"]?.location, site)
    }

    func testWordRegionPaletteAndLegacyCatalog() throws {
        let old = Data(#"{"source":"方音圖鑑","name":"乙","area":"北京 · 漢語-官話-北京 · 漢語"}"#.utf8)
        let legacy = try JSONDecoder().decode(WordTable.self, from: old)
        let directory = WordDirectory([legacy], reference: UITestFixtures.catalog.tables)
        let package = try XCTUnwrap(directory.byName["乙"])
        XCTAssertEqual(package.atlasColor, "#008080")
        XCTAssertEqual(package.dictionaryColor, "#008080")
        XCTAssertEqual(package.administrative, ["北京"])
    }

    func testLargePhoneticArrangement() async throws {
        let sorter = PhoneticSorter()
        let rows = (0..<3200).map { Reading(id: Int64($0), characters: "字", language: "甲", pronunciation: "ha1\tta2", note: "") }
        for initial in [true, false, true] {
            let key = PhoneticKey(revision: 1, tables: 1, character: "字", initial: initial)
            let items = try await sorter.arrange(rows, tables: [], key: key)
            XCTAssertEqual(Set(items.map(\.id)).count, 6400)
            XCTAssertEqual(items.compactMap(\.title).count, initial ? 2 : 1)
            XCTAssertEqual(items.filter { $0.base != nil }.map(\.count), [3200,3200])
        }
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
