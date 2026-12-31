import XCTest
@testable import MCPDictIOS

final class HistoricalResultOrderingTests: XCTestCase {
    private func defaults() throws -> UserDefaults {
        let suite = UUID().uuidString
        let value = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { value.removePersistentDomain(forName: suite) }
        return value
    }

    private func table(_ name: String, sequence: String, root: String = "歷史音", atlas: String = "A") -> TablePackage {
        TablePackage(id: name, name: name, fullName: name, atlas: [root], dictionary: [root],
                     administrative: [], source: "fixture", sourceCommit: "", recordCount: 1,
                     size: 1, sha256: "", url: URL(string: "https://example.com/table")!,
                     metadata: ["地圖集二排序": atlas, "音典排序": sequence, "歷史音": "#808080"])
    }

    func testBundledHistoricalSequenceMatchesRequestedOrderForBothClassifications() throws {
        let url = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("BundledTables/catalog.json")
        let tables = try JSONDecoder().decode(TableCatalog.self, from: Data(contentsOf: url)).tables
        let expected = ["鄭張上古", "白－沙上古", "文獻上古", "廣韻", "盛唐", "中唐", "北宋", "蒙古字韻", "中原音韻", "西儒耳目資", "老國音"]
        let prefs = try defaults()
        for grouping in [TableGrouping.atlas, .dictionary] {
            prefs.set(grouping.rawValue, forKey: "grouping.dictionary.語言")
            let ranks = ResultOrdering.ranks(tables, namespace: "dictionary", defaults: prefs)
            let actual = tables.filter { $0.atlas.first == "歷史音" || $0.dictionary.first == "歷史音" }
                .sorted { ranks[$0.name]! < ranks[$1.name]! }.map(\.name)
            XCTAssertEqual(actual, expected)
        }
    }

    func testGrayMarkedDialectsKeepTheirRanksAndHistoryUsesUpdatedMetadata() throws {
        let prefs = try defaults()
        let tables = [table("乙", sequence: "A-001"), table("甲", sequence: "A-002"),
                      table("丙", sequence: "A-000", root: "吳語"),
                      table("丁", sequence: "Z-001", root: "官話", atlas: "B")]
        let ranks = ResultOrdering.ranks(tables, namespace: "dictionary", defaults: prefs)
        XCTAssertLessThan(try XCTUnwrap(ranks["乙"]), try XCTUnwrap(ranks["甲"]))
        // Non-primary gray historical markers must not enter the historical sequence.
        let original = tables.sorted {
            let a = $0.metadata!["地圖集二排序"]!, b = $1.metadata!["地圖集二排序"]!
            return a == b ? $0.name < $1.name : a < b
        }
        for name in ["丙", "丁"] { XCTAssertEqual(ranks[name], original.firstIndex { $0.name == name }) }
        let updated = [table("乙", sequence: "A-003"), table("甲", sequence: "A-001")]
        let newRanks = ResultOrdering.ranks(updated, namespace: "dictionary", defaults: prefs)
        XCTAssertLessThan(try XCTUnwrap(newRanks["甲"]), try XCTUnwrap(newRanks["乙"]))
    }

    func testMissingSequenceAndMultipleReadingsHaveDeterministicOrder() throws {
        let prefs = try defaults()
        let tables = [table("未知", sequence: ""), table("晚", sequence: "A-002"), table("早", sequence: "A-001")]
        let ranks = ResultOrdering.ranks(tables, namespace: "dictionary", defaults: prefs)
        let rows = ["晚", "早", "未知", "早"].enumerated().map {
            Reading(id: Int64($0.offset), characters: "身", language: $0.element, pronunciation: "a", note: "")
        }
        let ordered = ResultOrdering.sorted(rows, ranks: ranks)
        XCTAssertEqual(ordered.map(\.id), [1, 3, 0, 2])
        XCTAssertEqual(CharacterResults.groups(ordered, character: "身").map(\.language), ["早", "晚", "未知"])
    }
}

extension HistoricalResultOrderingTests {
    @MainActor func testLegacyCustomSearchUsesCatalogOrderForHandAcrossLayoutsAndCache() async throws {
        let names = ["上海", "上海南市", "中原音韻", "大連", "威海", "廣韻", "文獻上古", "文登", "日語吳音", "日語漢音"]
        let url = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("BundledTables/catalog.json")
        let tables = try JSONDecoder().decode(TableCatalog.self, from: Data(contentsOf: url)).tables.filter { names.contains($0.name) }
        XCTAssertEqual(tables.count, names.count)
        let prefs = try defaults()
        prefs.set("自選", forKey: "selectionMode.dictionary")
        let legacy = #"{"current":"常用","scope":"","colorByScheme":false,"schemes":[{"name":"常用","languages":["上海","上海南市","中原音韻","大連","威海","廣韻","文獻上古","文登","日語吳音","日語漢音"]}]}"#
        prefs.set(Data(legacy.utf8), forKey: "customSchemes.dictionary")
        let model = AppModel(defaults: prefs)
        let state = model.languageSelection
        XCTAssertEqual(state.custom.selected, Set(names))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let db = try SQLiteConnection(url: file, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋)")
        for name in names.reversed() {
            _ = try db.rows("INSERT INTO langs VALUES ('手', ?, 'su3', '')", [name])
        }
        try await model.repository.open(file)
        model.installed = TableInstallation(catalogVersion: "test", tables: tables, databaseFile: nil)
        model.selectLanguages(state.custom.selected)
        model.query = "手"
        for grouping in [TableGrouping.atlas, .dictionary, .atlas] {
            state.grouping = grouping
            let dialects = grouping == .dictionary ? ["大連", "文登", "威海"] : ["威海", "文登", "大連"]
            let expected = ["文獻上古", "廣韻", "中原音韻"] + dialects + ["上海", "上海南市", "日語吳音", "日語漢音"]
            let ranks = ResultOrdering.ranks(tables, namespace: "dictionary", defaults: prefs)
            XCTAssertEqual(names.sorted { (ranks[$0] ?? Int.max) < (ranks[$1] ?? Int.max) }, expected)
            for _ in 0..<2 {
                await model.search()
                XCTAssertNil(model.error)
                XCTAssertEqual(model.resultCoverage?.names, expected)
                let groups = state.custom.inDisplayOrder(model.characterGroups("手"), language: { $0.language }, unique: false)
                XCTAssertEqual(groups.map(\.language), expected)
                let grid = ResultTableIndex(model.results)
                XCTAssertEqual(state.custom.inDisplayOrder(grid.languages, language: { $0 }, unique: true), expected)
            }
        }
    }

    func testExplicitRecordsPrecedeUnorderedAdditionsWithoutLosingDuplicates() {
        var scheme = CustomLanguageSchemes()
        scheme.setRecords([.init(language: "乙", color: nil, position: 0), .init(language: "甲", color: nil, position: 1),
                           .init(language: "乙", color: nil, position: 2)], in: 0)
        scheme.members.formUnion(["上海", "廣韻"])
        scheme.schemes.append(.init(name: scheme.current + "－子", languages: ["廣韻"]))
        let tables = [table("上海", sequence: "G", root: "吳語", atlas: "D"),
                      table("廣韻", sequence: "A"), table("甲", sequence: "B"), table("乙", sequence: "C")]
        let ranks = ResultOrdering.ranks(tables, grouping: .atlas, schemes: scheme)
        XCTAssertEqual(ranks, ["乙": 0, "甲": 1, "廣韻": 2, "上海": 3])
        let groups = ["乙", "甲", "廣韻", "廣韻", "上海"]
        XCTAssertEqual(scheme.inDisplayOrder(groups, language: { $0 }, unique: false),
                       ["乙", "甲", "乙", "廣韻", "廣韻", "廣韻", "廣韻", "上海"])
        XCTAssertEqual(scheme.inDisplayOrder(groups, language: { $0 }, unique: true), groups)
    }
}
