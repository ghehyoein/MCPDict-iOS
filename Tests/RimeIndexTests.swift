import XCTest
@testable import MCPDictIOS

final class RimeIndexTests: XCTestCase {
    func testRimeCategories() {
        XCTAssertEqual(RimeCategory.allCases, [.historical, .regional, .ancient])
        XCTAssertEqual(RimeCategory.historical.books, ["廣韻", "集韻", "平水韻", "蒙古字韻", "中原音韻", "西儒耳目資"])
        XCTAssertEqual(RimeCategory.regional.books, ["分韻撮要", "荆音韻彙", "蘇州評彈音韻"])
        XCTAssertEqual(RimeCategory.ancient.books, ["王力", "李方桂", "鄭張尚芳", "古音匯纂"])
        XCTAssertNil(Bundle.main.url(forResource: "rimes-切韻正心", withExtension: "json", subdirectory: "BundledTables"))
    }

    func testBundledSourcesAndReverseIndex() throws {
        let counts = ["集韻": 206, "平水韻": 106, "蒙古字韻": 15,
                      "中原音韻": 19, "西儒耳目資": 50, "分韻撮要": 52, "荆音韻彙": 24,
                      "蘇州評彈音韻": 20, "王力": 30, "李方桂": 23, "鄭張尚芳": 49, "古音匯纂": 33]
        for (name, count) in counts {
            let index = try RimeIndex(book: name)
            XCTAssertEqual(index.headings.count, count, name)
            for (i, heading) in index.headings.enumerated() {
                XCTAssertFalse(heading.name.isEmpty)
                for section in heading.sections {
                    XCTAssertFalse(section.characters.isEmpty)
                    XCTAssertEqual(Set(section.characters.map { Data($0.utf8) }).count, section.characters.count)
                    for character in section.characters {
                        XCTAssertTrue(index.matches(character).contains(i))
                    }
                }
            }
            XCTAssertTrue(index.matches("not a character").isEmpty)
        }
    }
    func testNoInferredRhymesAndMultipleReadings() throws {
        for name in ["王力", "李方桂", "鄭張尚芳", "古音匯纂"] {
            let index = try RimeIndex(book: name)
            XCTAssertTrue(index.matches("東").map { index.headings[$0].name }.contains("東"), name)
        }
        let compilation = try RimeIndex(book: "古音匯纂")
        XCTAssertEqual(compilation.matches("上").map { compilation.headings[$0].name }, ["陽"])
        XCTAssertEqual(Set(compilation.matches("个").map { compilation.headings[$0].name }), ["歌", "元"])
        let western = try RimeIndex(book: "西儒耳目資")
        let headwords = western.headings[2].sections.flatMap(\.characters).map { Data($0.utf8) }
        XCTAssertTrue(headwords.contains(Data("黹".utf8)))
        XCTAssertTrue(headwords.contains(Data("黹".utf8)))
        let index = try RimeIndex(book: "平水韻")
        XCTAssertEqual(index.matches("東").map { index.headings[$0].name }, ["上平1東"])
        XCTAssertGreaterThan(index.matches("行").count, 1)
    }
}
