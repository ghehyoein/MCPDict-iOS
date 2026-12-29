import XCTest
@testable import MCPDictIOS

final class MapRegisterTests: XCTestCase {
    private func table(_ name: String, _ tones: String) -> TablePackage {
        TablePackage(id: name, name: name, fullName: name, atlas: [], dictionary: [], administrative: [],
                     source: "", sourceCommit: "", recordCount: 0, size: 0, sha256: "",
                     url: URL(string: "https://github.com/osfans/MCPDict")!, metadata: ["聲調": tones],
                     location: TableLocation(longitude: 120, latitude: 28))
    }

    func testArchiveEightToneFieldWinsOverSourceIDAndFourToneNumber() throws {
        // In 1600福州, reading key 2 maps to the third eight-tone slot.
        let sample = table("1600福州", #"{"2":["","3","2","上","꜂"]}"#)
        let source = try XCTUnwrap(MapTone.inventory(sample).first)
        XCTAssertEqual(source.id, "2")
        XCTAssertEqual(source.name, "上")
        XCTAssertEqual(source.category, "陰上")
        XCTAssertEqual(MapToneSelection(inventory: [source], current: source.category).categories, ["陰上"])
        let pattern = MapTonePattern([source])
        XCTAssertEqual(pattern.cells.first?.row, .yin)
        XCTAssertEqual(pattern.cells.first?.name, "上")
        XCTAssertEqual(pattern.summary, "上 —")
    }

    func testAllRegistersAndSubdivisionLetters() {
        let labels = ["平", "平聲", "上聲", "上", "去", "去声", "入", "入聲"]
        let expected = ["陰平", "陽平", "陰上", "陽上", "陰去", "陽去", "陰入", "陽入"]
        for i in labels.indices {
            for suffix in ["", "a", "b"] {
                let tone = MapTone(id: "9", name: labels[i], pitch: "31", number: String(i + 1) + suffix)
                let cell = MapTonePattern.Cell(tone)
                XCTAssertEqual(cell.category, expected[i])
                XCTAssertEqual(cell.column, i / 2)
                XCTAssertEqual(cell.row, i.isMultiple(of: 2) ? .yin : .yang)
                XCTAssertEqual(cell.name, labels[i])
            }
        }
        let subdivision = MapTone(id: "5b", name: "去聲乙", pitch: "34", number: "5b")
        XCTAssertEqual(subdivision.category, "陰去乙")
        XCTAssertEqual(MapTonePattern.Cell(subdivision).qualifier, "乙")
    }

    func testExplicitAndMergedLabelsAndUnknownNumbers() {
        let cases: [(String, String, MapTonePattern.Cell.Row)] = [
            ("陽上", "3", .yang), ("下陰入", "8", .yin), ("陰平上", "2", .yin),
            ("陰平陽去", "5", .single), ("上去", "3", .yin), ("變調", "9a", .single),
            ("輕聲", "0", .single), ("上", "10", .single), ("入", "8?", .single),
            ("上", "", .single), ("去", "55", .single)
        ]
        for (label, number, expected) in cases {
            let tone = MapTone(id: "3", name: label, pitch: "55", number: number)
            XCTAssertEqual(MapTonePattern.Cell(tone).row, expected, label)
            XCTAssertEqual(tone.category, label)
        }
        let blank = MapTone(id: "8", name: "", pitch: "44", number: "3a")
        XCTAssertEqual(MapTonePattern.Cell(blank).row, .yin)
        XCTAssertTrue(blank.category.isEmpty)
    }

    func testAliasesAndOppositeRegistersSurviveComparisonAndExport() throws {
        let a = table("甲", #"{"1":["35","3a","2a","上",""],"2":["51","3b","2b","上聲",""],"3":["12","4","2c","上",""]}"#)
        let b = table("乙", #"{"3":["33","3","2a","陰上",""],"4":["21","4","2b","陽上",""]}"#)
        let tables = ["甲": a, "乙": b]
        let names = ["甲", "乙"]
        let index = try MapToneIndex(names: names, tables: tables, includePatterns: true)
        XCTAssertEqual(index.categories, ["陰上", "陽上"])
        XCTAssertEqual(index.values(for: "陰上"), ["甲": "35 / 51", "乙": "33"])
        XCTAssertEqual(index.values(for: "陽上"), ["甲": "12", "乙": "21"])
        var pattern = try XCTUnwrap(index.patterns["甲"])
        XCTAssertEqual(pattern.cells.map(\.name), ["上", "上聲", "上"])
        XCTAssertEqual(pattern.cells.map(\.row), [.yin, .yin, .yang])
        pattern.mode = .category
        pattern.highlight = "陰上"
        XCTAssertEqual(pattern.visibleTones.map(\.pitch), ["35", "51"])
        let matrix = MapToneComparisonTable(names: names, reference: nil, tables: tables)
        XCTAssertEqual(matrix.rows.map(\.id.label), ["陰上", "陽上"])
        XCTAssertEqual(matrix.rows.map(\.register), [.yin, .yang])
        XCTAssertEqual(matrix.columns[0].values[.named("陰上")], ["35", "51"])
        XCTAssertEqual(matrix.columns[0].values[.named("陽上")], ["12"])
        XCTAssertTrue(matrix.csv().contains("\"陰上\",\"35 / 51\",\"33\""))
    }
}
