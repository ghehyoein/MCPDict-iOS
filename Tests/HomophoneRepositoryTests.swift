import XCTest
@testable import MCPDictIOS

final class HomophoneRepositoryTests: XCTestCase {
    func testCompleteTablePreservesVariantGroupsPolyphonyAndSourceOrder() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let db = try SQLiteConnection(url: file, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋, columnsize=0)")
        try db.batch("INSERT INTO langs(rowid, 字組, 語言, 讀音, 註釋) VALUES(?,?,?,?,?)") { insert in
            try insert(["314", "樂", "甲", "ŋɔk8", "音樂"])
            try insert(["300", "𰻞", "甲", "piaŋ2", ""])
            try insert(["90", "樂 乐", "甲", "lɔk8/lo6", "快樂\t原註"])
            try insert(["80", "甲", "甲-乙", "ka3", "其他點"])
            try insert(["81", "好", "◇", "hau3", ""])
        }
        let repository = DictionaryRepository()
        try await repository.open(file)
        let rows = try await repository.toolLanguageRows("甲")
        XCTAssertEqual(rows, [
            Reading(id: 90, characters: "樂 乐", language: "甲", pronunciation: "lɔk8/lo6", note: "快樂\t原註"),
            Reading(id: 300, characters: "𰻞", language: "甲", pronunciation: "piaŋ2", note: ""),
            Reading(id: 314, characters: "樂", language: "甲", pronunciation: "ŋɔk8", note: "音樂")
        ])
        let symbol = try await repository.toolLanguageRows("◇")
        XCTAssertEqual(symbol.map(\.id), [81])
        let absent = try await repository.toolLanguageRows("乙")
        XCTAssertTrue(absent.isEmpty)
    }
}
