import XCTest
@testable import MCPDictIOS

final class MapReadingCopyTests: XCTestCase {
    private func seed(_ url: URL) throws {
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋)")
        _ = try db.rows("""
            INSERT INTO langs VALUES ('中 忠','甲','tsu1/tsu2','example'),
                                     ('中','乙','zu1','乙註'),('中','丙','zu2','丙註')
            """)
    }

    @MainActor func testCopyUsesSubmittedMapScopeIndependentlyOfDictionaryAndDraft() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: url)
            defaults.removePersistentDomain(forName: suite)
        }
        try seed(url)
        let model = AppModel(defaults: defaults)
        try await model.repository.open(url)
        model.selectLanguages(["丙"])
        model.query = "中"
        await model.search()
        XCTAssertNil(model.error)
        model.selectLanguages(["乙"])
        let scope: Set<String> = ["甲", "乙"]
        let all = try await model.readingsForCopy(["中"], language: nil, submittedNames: scope)
        XCTAssertEqual(Set(all.map(\.language)), scope)
        let local = try await model.readingsForCopy(["中"], language: "甲", submittedNames: scope)
        XCTAssertEqual(local.map(\.language), ["甲"])
        let dictionary = try await model.readingsForCopy(["中"], language: nil)
        XCTAssertEqual(dictionary.map(\.language), ["丙"])
        let empty = try await model.readingsForCopy(["中"], language: nil, submittedNames: [])
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(model.selectedLanguageNames, ["乙"])
    }

    func testMapDetailsTargetMatchedGlyphReadingAndNoteInEveryMode() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try seed(url)
        let repository = DictionaryRepository()
        try await repository.open(url)
        let table = TablePackage(id: "甲", name: "甲", fullName: "甲", atlas: [], dictionary: [],
                                 administrative: [], source: "", sourceCommit: "", recordCount: 1,
                                 size: 1, sha256: "", url: url, metadata: ["字表來源": "《甲》", "參考文獻": "《乙》"],
                                 location: TableLocation(longitude: 120, latitude: 29))
        for (mode, query) in [(SearchMode.character, "忠"), (.note, "example"), (.pronunciation, "tsu2")] {
            let result = try await repository.mapSearch(query, mode: mode, names: ["甲"])
            let key = mode == .pronunciation ? "" : "忠"
            let group = try XCTUnwrap(result.groups[key])
            let projection = MapProjection(group: group, mode: mode, tableByName: ["甲": table],
                                           colorGrouping: .atlas, colors: [:], toneStyle: "hidden", pitchStyle: "hidden")
            let point = try XCTUnwrap(projection.project(["甲"]).first)
            XCTAssertEqual(point.opensReading, true)
            if mode == .pronunciation { XCTAssertEqual(point.reading, "中 / 忠") }
            let context = MapReadingContext(table: table, character: key.isEmpty ? query : key,
                                            lines: try XCTUnwrap(group["甲"]), comparing: nil,
                                            mode: mode, submittedNames: ["甲"])
            let rows = context.lines.indices.map { context.reading(at: $0) }
            let row = try XCTUnwrap(rows.first { $0.characters == "忠" && $0.pronunciation == "tsu2" })
            XCTAssertEqual(row.note, "example")
            XCTAssertEqual(row.language, "甲")
            XCTAssertEqual(rows.count, 2)
            let copy = ReadingCopy.render([row], plain: false, references: true,
                                          style: "hidden", pitch: "hidden") { _ in table }
            XCTAssertTrue(copy.hasPrefix("[甲] tsu2example"))
            XCTAssertTrue(copy.hasSuffix("《甲》\n《乙》"))
        }
    }
}
