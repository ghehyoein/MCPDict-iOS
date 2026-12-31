import XCTest
@testable import MCPDictIOS

final class Release112Tests: XCTestCase {
    private func table(_ name: String) -> TablePackage {
        TablePackage(id: "id-" + name, name: name, fullName: name, atlas: [], dictionary: [],
                     administrative: [], source: "", sourceCommit: "", recordCount: 1, size: 0,
                     sha256: "", url: ToneDisplay.previewTable.url)
    }

    func testSelectionInsidePartialCatalogKeepsHiddenMembersAndColors() {
        var custom = CustomLanguageSchemes()
        custom.current = "甲"
        custom.schemes = [
            .init(name: "甲", languages: ["一", "二"]),
            .init(name: "甲－子", languages: ["二", "三"], languageColors: ["三": "123456"],
                  records: [.init(language: "三", color: "123456", position: 8)]),
            .init(name: "乙", languages: ["二"])
        ]
        let tables = ["一", "二", "四"].map { table($0) }
        let paths = custom.classificationPaths(for: tables)
        XCTAssertEqual(paths["id-二"], [["甲"], ["甲", "子"], ["乙"]])
        XCTAssertEqual(paths["id-四"], [[]])
        let index = SelectionIndex(tables: tables, grouping: .custom, additionalPaths: paths)
        XCTAssertEqual(index.selectedIDs(for: custom.selected), ["id-一", "id-二"])
        let ids: Set<String> = ["id-二", "id-四"]
        let selection = index.selectedNames(for: ids, preserving: custom.selected)
        custom.selectCurrent(selection)
        XCTAssertEqual(custom.selected, ["二", "三", "四"])
        XCTAssertEqual(custom.schemes[1].languages, ["二", "三"])
        XCTAssertEqual(custom.schemes[1].languageColors?["三"], "123456")
        XCTAssertEqual(custom.schemes[1].records?.first?.position, 8)
        XCTAssertEqual(index.selectedNames(for: ids), ["二", "四"])
    }

    func testNotebookFilterKeepsOrderAndFirstTableForEachReading() {
        let first = SavedReading(reading: Reading(id: 1, characters: "中 忠 中", language: "乙", pronunciation: "a1", note: ""))
        let second = SavedReading(reading: Reading(id: 2, characters: "中", language: "甲", pronunciation: "a1", note: ""))
        let entries = [first, second]
        let readings = NotebookFilter(entries: entries, category: .pronunciation, selectedKey: "removed")
        XCTAssertEqual(readings.currentKey, "a1")
        XCTAssertEqual(readings.tablesByReading["a1"], "乙")
        XCTAssertEqual(readings.shown.map(\.id), [first.id, second.id])
        let chars = NotebookFilter(entries: entries, category: .character, selectedKey: "忠")
        XCTAssertEqual(chars.keys, ["中", "忠"])
        XCTAssertEqual(chars.shown.map(\.id), [first.id])
        XCTAssertEqual(NotebookFilter(entries: entries, category: .hidden, selectedKey: "忠").shown.count, 2)
        XCTAssertTrue(NotebookFilter(entries: [], category: .language, selectedKey: "乙").shown.isEmpty)
    }

    @MainActor func testGridMenuCopiesTheTappedCharacterAndOriginalNote() async {
        let row = Reading(id: 1, characters: "中 忠", language: "甲", pronunciation: "a1", note: "註")
        let grid = ResultTableIndex([row])
        XCTAssertEqual(grid.visibleLanguages(for: ["忠"]), ["甲"])
        XCTAssertEqual(grid.visibleLanguages(for: ["中", "忠"]), ["甲"])
        XCTAssertTrue(grid.visibleLanguages(for: []).isEmpty)
        let action = DictionaryReadingActions(reading: row, cellCharacter: "忠")
        XCTAssertEqual(action.reading.characters, "忠")
        let text = await ReadingCopy.renderMatches([row], for: action.reading, variants: ["中", "忠"],
                                                   references: false, style: "baSheng", pitch: "curve", tables: [:])
        XCTAssertEqual(text, "[甲] 忠 a1{註}")
    }
}
