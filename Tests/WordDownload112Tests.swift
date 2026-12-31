import XCTest
@testable import MCPDictIOS

final class WordDownload112Tests: XCTestCase {
    private let header = "汉字\t音标\t释义\t注释\t拼音\n"

    func testCurrentAndLegacyFormatsPreserveFieldsAndQuoting() throws {
        let input = "\u{FEFF}" + header + "起风\t\t刮风\t开始刮风\tqǐ fēng\r\n"
            + "𰻞\tpiaŋ\t\"例\t句\n\"\"引文\"\"\"\t\t\n"
            + "甲\t\t\t補充\t\n甲\t\t\t補充\t"
        let rows = try WordFeed.parseTSV(Data(input.utf8))
        XCTAssertEqual(rows, [
            ["起风", "", "刮风（开始刮风）", "qǐ fēng"],
            ["𰻞", "piaŋ", "例\t句\n\"引文\"", ""],
            ["甲", "", "（補充）", ""]
        ])
        for text in ["詞語\t拼音\t解釋\n日頭\tnit\t太陽",
                     "汉字\t音标\t注释\t拼音\n日頭\tnit\t太陽\t",
                     "詞語\t音標\t解釋\t拼音\r\n日頭\tnit\t太陽\t\r\n"] {
            XCTAssertEqual(try WordFeed.parseTSV(Data(text.utf8)), [["日頭", "nit", "太陽", ""]])
        }
    }

    func testExactDuplicatesAndCompatibilityIdeographs() throws {
        let input = header + "流\ta\t\t\t\n\u{F9CA}\ta\t\t\t\n流\ta\t\t\t\n"
        let rows = try WordFeed.parseTSV(Data(input.utf8))
        XCTAssertEqual(rows.map { Array($0[0].utf8) }, [Array("流".utf8), Array("\u{F9CA}".utf8)])
    }

    func testRemarkAndSpellingAvailableAfterRestartAndFailedUpdate() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WordStore(url: url)
        let table = WordTable(source: .mcp, name: "甲", location: nil, area: "")
        let raw = header + "起风\ta\t刮风\t开始刮风\tqǐ fēng\n"
        try await store.replace(table, rows: WordFeed.parseTSV(Data(raw.utf8)))
        let broken = [header, raw + "缺欄\ta\tb\tc", raw + "甲\ta\t\"未結束\t\t", raw + "甲\ta\t\0\t\t",
                      "錯誤\t音标\t释义\t注释\t拼音\n甲\tb\tc\t\t"]
        for input in broken { XCTAssertThrowsError(try WordFeed.parseTSV(Data(input.utf8))) }
        let reopened = WordStore(url: url)
        let saved = try await reopened.installed()
        XCTAssertEqual(saved.first?.count, 1)
        let found = try await reopened.search(WordQuery(text: "qǐ fēng"))
        XCTAssertEqual(found.entries.first?.head, "起风")
        XCTAssertEqual(found.entries.first?.note, "刮风（开始刮风）")
        XCTAssertEqual(found.entries.first?.spelling, "qǐ fēng")
        let map = try await reopened.search(WordQuery(text: "开始"), limit: 0, includeMapNotes: true)
        XCTAssertEqual(map.mapNotes["甲"], "起风  刮风（开始刮风）")
    }
}
