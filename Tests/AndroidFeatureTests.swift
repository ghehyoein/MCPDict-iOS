import XCTest
@testable import MCPDictIOS

final class AndroidFeatureTests: XCTestCase {
    func testTableExportUsesVisibleAxisAndKeepsMissingCells() {
        let index = ResultTableIndex([
            Reading(id: 1, characters: "甲", language: "A", pronunciation: "a", note: "註\n一"),
            Reading(id: 2, characters: "甲", language: "A", pronunciation: "b", note: ""),
            Reading(id: 3, characters: "乙", language: "B", pronunciation: "c", note: "")
        ])
        let vertical = index.tsv(characters: ["甲"], languagesAsRows: false, includeNotes: true, format: { $0.pronunciation })
        XCTAssertEqual(vertical.components(separatedBy: "\n").last, "甲\ta 註 一 / b")
        XCTAssertFalse(vertical.contains("B"))
        let horizontal = index.tsv(characters: index.characters, languagesAsRows: true, includeNotes: false, format: { $0.pronunciation })
        XCTAssertEqual(Array(horizontal.components(separatedBy: "\n").dropFirst()), ["A\ta / b\t", "B\t\tc"])
    }

    func testOrderedDuplicatesAndFullNamesSurviveExchangeAndBranchMove() throws {
        var table = UITestFixtures.catalog.tables[0]
        var data = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(table)) as? [String: Any])
        data["fullName"] = "語言全名"; data["name"] = "甲"
        table = try JSONDecoder().decode(TablePackage.self, from: JSONSerialization.data(withJSONObject: data))
        var source = CustomLanguageSchemes()
        source.schemes = [.init(name: "方案", languages: ["甲"]), .init(name: "方案－子", languages: ["乙"])]
        source.setRecords([.init(language: "甲", color: "#123456", position: 0),
                           .init(language: "甲", color: "#112233", position: 2)], in: 0)
        source.setRecords([.init(language: "乙", color: "#223344", position: 1)], in: 1)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xlsx")
        defer { try? FileManager.default.removeItem(at: url) }
        try AndroidSchemeWorkbook.exchange(source, root: "方案", tables: [table], references: true).write(to: url)
        var output = try AndroidSchemeWorkbook.read(url, tables: [table]).merging(into: CustomLanguageSchemes())
        let root = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "-", with: "－")
        XCTAssertEqual(output.orderedLanguages(root: root, unique: false), ["甲", "乙", "甲"])
        XCTAssertEqual(output.orderedLanguages(root: root, unique: true), ["甲", "乙"])
        XCTAssertTrue(output.move(root + "－子", under: nil))
        XCTAssertFalse(output.move("子", under: "子"))
        let index = try XCTUnwrap(output.schemes.firstIndex(where: { $0.name == root }))
        XCTAssertEqual(output.schemes[index].orderedRecords.map { $0.color ?? output.configuredColor(at: index) }, ["#123456", "#112233"])
    }

    func testReferenceCandidateSearchUsesRealSupplementaryDatabase() async throws {
        let source = try await CharacterReferenceIndex.shared.lookup("一")
        let code = try XCTUnwrap(source.values["五筆86"]?.split(separator: " ").first)
        let candidates = try await CharacterReferenceIndex.shared.reverseLookup(field: "五筆86", input: String(code), offset: 0)
        XCTAssertTrue(candidates.contains { $0["hz"] == "一" })
        let books = try await CharacterReferenceIndex.shared.reverseLookup(field: "全部辭典", input: "天地", offset: 0)
        XCTAssertFalse(books.isEmpty)
        XCTAssertTrue(books.allSatisfy { $0["value"]?.contains("天地") == true })
    }
}

extension AndroidFeatureTests {
    func testPronunciationAliasesRespectLanguageAndNotesCombineTerms() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋)")
        for lang in ["普通話", "香港"] {
            _ = try db.rows("INSERT INTO langs VALUES (?,?,?,?)", ["星", lang, "xing1", "頭和尾"])
        }
        let repo = DictionaryRepository(); try await repo.open(url)
        let hits = try await repo.search("ㄒㄧㄥ", mode: .pronunciation, language: "")
        XCTAssertEqual(hits.map(\.language), ["普通話"])
        let notes = try await repo.search("尾 頭", mode: .note, language: "", languages: ["香港"])
        XCTAssertEqual(notes.map(\.language), ["香港"])
    }
}

extension AndroidFeatureTests {
    func testRecentlyDeletedRestoresOneDuplicateWithItsOwnColor() throws {
        var store = CustomLanguageSchemes()
        let rows: [CustomLanguageSchemes.MemberRecord] = [
            .init(language: "甲", color: "#123456", position: 0),
            .init(language: "甲", color: "#ABCDEF", position: 1)
        ]
        store.setRecords(rows, in: 0)
        var backup = store.schemes[0]
        backup.records = [rows[0]]
        let deleted = DeletedCollection(title: "自選分區", schemes: [backup], recordIndex: 0)
        store.setRecords([rows[1]], in: 0)
        XCTAssertEqual(try deleted.restoringSchemes(into: store).schemes[0].orderedRecords, rows)
    }
}
