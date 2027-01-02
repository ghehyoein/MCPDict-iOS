import XCTest
import UIKit
@testable import MCPDictIOS

final class DictionaryCoverageTests: XCTestCase {
    private func database() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋)")
        _ = try db.rows("""
            INSERT INTO langs VALUES ('中','甲','ka1','甲註'),('中','甲','ka2','甲註'),
                                     ('忠','乙','ka3','甲註'),('中 忠','丙','si1','別註')
            """)
        return url
    }

    @MainActor func testSubmittedScopeAndSelectedCharacterSurviveDraftAndHandoff() async throws {
        let url = try database()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: url)
            defaults.removePersistentDomain(forName: suite)
        }
        let model = AppModel(defaults: defaults)
        try await model.repository.open(url)
        model.languages = ["甲", "乙", "丙", "丁"]
        XCTAssertNil(model.characterMatches)
        model.query = "中忠"
        await model.search()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.resultCoverage?.all.count, 3)
        XCTAssertEqual(model.resultCoverage?.all.missing, ["丁"])
        XCTAssertEqual(model.characterMatches?.count, 2)
        XCTAssertEqual(model.characterMatches?.missing, ["乙", "丁"])
        model.selectLanguages(["丁"])
        model.selectedResultCharacter = "忠"
        XCTAssertEqual(model.characterMatches?.count, 2)
        XCTAssertEqual(model.characterMatches?.missing, ["甲", "丁"])
        model.openResultOnMap("忠")
        XCTAssertEqual(model.mapHandoff?.names, Set(model.languages))
        await model.search()
        XCTAssertEqual(model.characterMatches?.count, 0)
        XCTAssertEqual(model.characterMatches?.missing, ["丁"])
        model.query = ""
        await model.search()
        XCTAssertNil(model.characterMatches)
        model.resetSettings()
        XCTAssertNil(model.resultCoverage)
        XCTAssertEqual(model.resultQuery, "")
    }

    func testNoteAndPronunciationDeduplicateLanguagesAcrossPages() async throws {
        let url = try database()
        defer { try? FileManager.default.removeItem(at: url) }
        let repo = DictionaryRepository()
        try await repo.open(url)
        let selection = ["甲", "乙", "丙", "丁", "丁"]
        let notes = try await PreparedDictionarySearch.run(("甲註", .note, "", selection), tables: [], range: .all,
                                                            repository: repo, previous: [])
        let coverage = try XCTUnwrap(notes.coverage)
        XCTAssertEqual(coverage.all.count, 2)
        XCTAssertEqual(coverage.all.missing, ["丙", "丁"])
        XCTAssertEqual(coverage.matches(for: notes.groups["中"] ?? []).missing, ["乙", "丙", "丁"])
        XCTAssertEqual(coverage.matches(for: notes.groups["忠"] ?? []).missing, ["甲", "丙", "丁"])
        let grid = ResultTableIndex(notes.rows)
        let visible = grid.visibleLanguages(for: ["忠"])
        XCTAssertEqual(DictionaryPointMatches(scope: coverage.names, hits: Set(visible)).missing, ["甲", "丙", "丁"])
        let previous = [Reading(id: 0, characters: "文", language: "丙", pronunciation: "ka1", note: "")]
        let sounds = try await PreparedDictionarySearch.run(("ka", .pronunciation, "", selection), tables: [], range: .all,
                                                             repository: repo, previous: previous)
        XCTAssertEqual(sounds.coverage?.all.count, 3)
        XCTAssertEqual(sounds.coverage?.all.missing, ["丁"])
        let empty = try await PreparedDictionarySearch.run(("ka", .pronunciation, "", []), tables: [], range: .all,
                                                            repository: repo, previous: [])
        XCTAssertEqual(empty.coverage?.all.count, 0)
        XCTAssertEqual(empty.coverage?.all.missing, [])
    }

    func testDenseCoverageInRankOrderWithoutRepeatedLanguages() throws {
        let names = (0..<3306).map { "點\($0)" }
        let ranks = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, $0.offset) })
        let rows = (0..<33060).map {
            Reading(id: Int64($0), characters: "中", language: names[$0 % 1653], pronunciation: "tɕiɔŋ1", note: "")
        }
        let coverage = try DictionaryCoverage(scope: Array(names.reversed()) + names, ranks: ranks, rows: rows)
        XCTAssertEqual(coverage.names, names)
        XCTAssertEqual(coverage.all.count, 1653)
        XCTAssertEqual(coverage.all.missing, Array(names.suffix(1653)))
        XCTAssertEqual(coverage.matches(for: []).missing, names)
    }

    @MainActor func testMissingIndexFollowsZeroAndUpdatesAfterVariantChange() {
        let coordinator = PhoneticIndex.Coordinator()
        let table = UITableView()
        let zero = PhoneticOutput.Group(id: PhoneticAnchor(title: ""), start: 0, end: 1)
        var target: String?
        coordinator.jump = { target = $0 }
        coordinator.update([zero], table: table, missingTitle: "未查到")
        XCTAssertEqual(coordinator.titles, ["∅", "未查到"])
        _ = coordinator.tableView(table, sectionForSectionIndexTitle: "未查到", at: 1)
        XCTAssertEqual(target, PhoneticAnchor.missing.title)
        coordinator.update([], table: table, missingTitle: "未查到")
        XCTAssertEqual(coordinator.titles, ["未查到"])
        coordinator.update([zero], table: table)
        XCTAssertEqual(coordinator.titles, ["∅"])
        XCTAssertEqual(coordinator.targets, [""])
    }

    @MainActor func testPickerRefinesSubmittedScopeUntilExplicitSearch() async throws {
        let url = try database()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: url)
            defaults.removePersistentDomain(forName: suite)
        }
        let model = AppModel(defaults: defaults)
        try await model.repository.open(url)
        model.languages = ["甲", "乙", "丙"]
        model.selectLanguages(["甲"])
        model.mode = .note
        model.query = "甲註"
        await model.search()
        model.selectLanguages(["乙"])
        await model.search(queryOverride: "註", modeOverride: .note)
        XCTAssertEqual(model.resultCoverage?.names, ["甲"])
        XCTAssertEqual(model.results.map(\.language), ["甲", "甲"])
        XCTAssertEqual(model.query, "甲註")
        XCTAssertEqual(model.selectedLanguageNames, ["乙"])
        await model.search()
        XCTAssertEqual(model.results.map(\.language), ["乙"])
    }
}
