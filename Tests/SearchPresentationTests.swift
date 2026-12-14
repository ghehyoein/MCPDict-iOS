import XCTest
import UIKit
@testable import MCPDictIOS

final class SearchPresentationTests: XCTestCase {
    @MainActor func testNativeIndexAddressesEveryGroupAfterReload() {
        let coordinator = PhoneticIndex.Coordinator()
        let table = UITableView()
        let groups = (0..<100).map { i in
            PhoneticOutput.Group(id: PhoneticAnchor(title: i == 0 ? "" : "tɕ" + String(i)), start: i, end: i + 1)
        }
        coordinator.update(groups, table: table)
        var targets: [String] = []
        coordinator.jump = { targets.append($0) }
        let labels = coordinator.sectionIndexTitles(for: table) ?? []
        XCTAssertEqual(labels.first, "∅")
        for (i, title) in labels.enumerated() {
            XCTAssertEqual(coordinator.tableView(table, sectionForSectionIndexTitle: title, at: i), i)
        }
        XCTAssertEqual(targets, groups.map { $0.id.title })
        coordinator.update([groups[9]], table: table)
        _ = coordinator.tableView(table, sectionForSectionIndexTitle: "tɕ99", at: 99)
        XCTAssertEqual(targets.count, 100)
        _ = coordinator.tableView(table, sectionForSectionIndexTitle: "tɕ9", at: 0)
        XCTAssertEqual(targets.last, "tɕ9")
    }

    @MainActor func testTableWindowBounds() {
        XCTAssertEqual(DictionaryResultTable.columnWindow(first: 0, width: 390, count: 0), 0..<0)
        XCTAssertEqual(DictionaryResultTable.columnWindow(first: 0, width: 390, count: 10), 0..<10)
        for i in [0, 500, 3305] {
            let window = DictionaryResultTable.columnWindow(first: i, width: 390, count: 3306)
            XCTAssertTrue(window.contains(i))
            XCTAssertLessThan(window.count, 12)
        }
    }
    func testUnicodeAndPhoneticIndex() async throws {
        XCTAssertEqual(CharacterVariants.pickerChoices("U+4E2D"), CharacterVariants.pickerChoices("中"))
        XCTAssertEqual(CharacterVariants.pickerChoices("u+20000").first, "𠀀")
        let sorter = PhoneticSorter()
        let rows = (0..<1000).map { i in
            Reading(id: Int64(i), characters: "字", language: "甲", pronunciation: ["ka1", "tu2", "pa3", "ko4"][i % 4], note: "")
        }
        for initial in [true, false] {
            let key = PhoneticKey(revision: 1, tables: 0, character: "字", initial: initial)
            let result = try await sorter.output(rows, tables: [], key: key)
            XCTAssertGreaterThan(result.groups.count, 1)
            XCTAssertEqual(result.groups.flatMap { Array($0.start..<$0.end) }, Array(result.items.indices))
            XCTAssertEqual(result.blocks.flatMap { Array($0.start..<$0.end) }, Array(result.items.indices))
            XCTAssertEqual(Set(result.blocks.map(\.id)).count, result.blocks.count)
            XCTAssertEqual(result.blocks.filter { $0.id.offset == 0 }.map(\.id), result.groups.map(\.id))
            for group in result.groups {
                XCTAssertEqual(result.items[group.start].title, group.id.title)
            }
        }
    }
    @MainActor func testPartialCatalogAndMergedWordCredits() throws {
        let first = WordTable(source: .mcp, name: "甲", location: nil, area: "",
                              metadata: ["來源": "書", "說明": "舊版說明"])
        let second = WordTable(source: .atlas, name: "甲", location: nil, area: "",
                               metadata: ["詞表來源": "田調", "詞表說明": "附註"])
        XCTAssertEqual(WordLibrary.missingSources(in: []), [.mcp])
        XCTAssertTrue(WordLibrary.missingSources(in: [first]).isEmpty)
        XCTAssertEqual(WordLibrary.missingSources(in: [second]), [.mcp])
        XCTAssertTrue(WordLibrary.missingSources(in: [first, second]).isEmpty)
        let sources = [second, first]
        let table = try XCTUnwrap(WordDirectory(sources, reference: []).byName["甲"])
        let profile = WordProfile(table: table, archives: sources)
        XCTAssertEqual(profile.fields["詞表來源"], "書\n田調")
        XCTAssertEqual(profile.fields["詞表說明"], "舊版說明\n附註")
    }
    func testHiddenWordArchivesSurviveRefreshSearchExportAndRemoval() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let raw = WordStore(url: url)
        let mcp = WordTable(source: .mcp, name: "甲", location: nil, area: "")
        let shared = WordTable(source: .atlas, name: "甲", location: nil, area: "")
        let separate = WordTable(source: .atlas, name: "乙", location: nil, area: "")
        try await raw.replace(mcp, rows: [["月光", "a", "", ""]])
        try await raw.replace(shared, rows: [["落雨", "b", "", ""]])
        try await raw.replace(separate, rows: [["日頭", "c", "", ""]])
        let visible = WordStore(url: url, visibleSources: WordSource.enabled)
        let local = try await visible.refreshProfiles([mcp])
        XCTAssertEqual(local.map(\.id), [mcp.id])
        let query = WordQuery(pointNames: [mcp.id: "甲", shared.id: "甲", separate.id: "乙"])
        let map = try await visible.search(query, limit: 0)
        XCTAssertEqual(map.counts, ["甲": 1])
        let export = try await visible.exportWords(query)
        XCTAssertEqual(String(decoding: export, as: UTF8.self), "#詞語\t音標\t解釋\t拼音\n月光\ta\t\t\n")
        try await visible.remove(Set(query.pointNames.keys))
        let empty = try await visible.search(WordQuery())
        XCTAssertEqual(empty.total, 0)
        let restored = try await WordStore(url: url).search(WordQuery())
        XCTAssertEqual(Set(restored.entries.map(\.head)), ["落雨", "日頭"])
    }

    func testMergedProfileSourcesAndTSV() async throws {
        let mcp = WordTable(source: .mcp, name: "甲", location: nil, area: "", file: "https://example.org/table.tsv",
                            metadata: ["語言": "甲話", "來源": "書", "字表來源": "備用", "字表品質説明": "備註"])
        let atlas = WordTable(source: .atlas, name: "甲", location: nil, area: "", count: 2, metadata: ["省": "乙"])
        let list = [atlas, mcp]
        let point = try XCTUnwrap(WordDirectory(list, reference: []).byName["甲"])
        let profile = WordProfile(table: point, archives: list)
        XCTAssertEqual(profile.fields["名稱"], "甲話")
        XCTAssertEqual(profile.fields["詞表來源"], "書")
        XCTAssertEqual(profile.fields["詞表品質說明"], "備註")
        XCTAssertEqual(profile.fields["地點"], "乙")
        XCTAssertEqual(profile.fields["文件名"], "table.tsv")
        XCTAssertTrue(mcp.needsDownload(over: nil))
        XCTAssertFalse(mcp.needsDownload(over: mcp))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WordStore(url: url)
        let row = ["字", "t", "例\n\"例\"", ""]
        try await store.replace(mcp, rows: [row])
        try await store.replace(atlas, rows: [row, ["文", "v", "", ""]])
        var revision = mcp
        revision.gitBlob = "unchanged"
        var other = revision
        other.file = "https://example.org/next/table.tsv"
        XCTAssertFalse(other.needsDownload(over: revision))
        other.gitBlob = "updated"
        XCTAssertTrue(other.needsDownload(over: revision))
        revision.metadata?["錄入人"] = "甲"
        let synced = try await store.refreshProfiles([revision])
        XCTAssertEqual(synced.first(where: { $0.id == mcp.id })?.metadata?["錄入人"], "甲")
        let total = try await store.search(profile.query, limit: 0)
        XCTAssertEqual(total.total, 2)
        let data = try await store.exportWords(XCTUnwrap(profile.fileQuery))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "#詞語\t音標\t解釋\t拼音\n字\tt\t\"例\n\"\"例\"\"\"\t\n")
    }
}
