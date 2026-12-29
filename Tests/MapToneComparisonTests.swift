import XCTest
import UIKit
@testable import MCPDictIOS

final class MapToneComparisonTests: XCTestCase {
    private typealias Matrix = MapToneComparisonTable

    private func table(_ name: String, tones: String) -> TablePackage {
        TablePackage(id: name, name: name, fullName: name, atlas: [], dictionary: [], administrative: [],
                     source: "《範例》", sourceCommit: "", recordCount: 0, size: 0, sha256: "",
                     url: URL(string: "https://github.com/osfans/MCPDict")!,
                     metadata: ["聲調": tones, "參考文獻": "甲\n乙"])
    }

    private var a: TablePackage {
        table("甲", tones: #"{"1":["33","1","1a","陰平",""],"2":["31","2","1b","陽平",""],"3":["35","3","2a","陰上",""],"4":["35","4","2b","陽上",""],"7":["5","7","4a","上陰入",""],"8":["3","7","4a","下陰入",""],"9":["","","","輕聲",""]}"#)
    }

    private var b: TablePackage {
        table("乙", tones: #"{"1":["44","1","1a","陰平",""],"3":["51","3","2","上",""],"7":["213","7","4a","陰入",""],"8":["35","8","","變調",""],"10":["51-42","","","變調",""]}"#)
    }

    func testComparisonPreservesSourceCategoriesAndSpecialValues() {
        let matrix = Matrix(names: ["甲", "乙"], reference: nil, tables: ["甲": a, "乙": b])
        XCTAssertEqual(matrix.rows.map(\.id.label), ["陰平", "陽平", "陰上", "陽上", "陰入", "上陰入", "下陰入", "輕聲", "變調"])
        let first = matrix.columns[0].values
        XCTAssertNil(first[.named("上")])
        XCTAssertNil(first[.named("陰入")])
        XCTAssertEqual(first[.named("陰上")], ["35"])
        XCTAssertEqual(first[.named("陽上")], ["35"])
        XCTAssertEqual(first[.named("上陰入")], ["5"])
        XCTAssertEqual(first[.named("下陰入")], ["3"])
        XCTAssertEqual(first[.named("輕聲")], [""])
        let second = matrix.columns[1].values
        XCTAssertEqual(second[.named("陰上")], ["51"])
        XCTAssertNil(second[.named("上")])
        XCTAssertEqual(second[.named("變調")], ["35", "51-42"])
        XCTAssertEqual(matrix.rows.last?.count, 2)
        XCTAssertNil(second[.named("輕聲")])
    }

    func testPinningAndExportFollowVisibleColumnsAndKeepSources() {
        let matrix = Matrix(names: ["甲", "乙", "甲", "丙"], reference: "乙", tables: ["甲": a, "乙": b])
        XCTAssertEqual(matrix.pinned, "乙")
        XCTAssertEqual(matrix.columns.map(\.id), ["乙", "甲"])
        let csv = matrix.csv()
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}"))
        XCTAssertTrue(csv.contains("\"乙\",\"甲\"\r\n"))
        XCTAssertTrue(csv.contains("\"陰平\",\"44\",\"33\""))
        XCTAssertTrue(csv.contains("\"變調\",\"35 / 51-42\",\"\""))
        XCTAssertTrue(csv.contains("《範例》"))
        XCTAssertTrue(csv.contains("\"甲\n乙\""))
        let unpinned = Matrix(names: ["甲"], reference: "乙", tables: ["甲": a, "乙": b])
        XCTAssertNil(unpinned.pinned)
        XCTAssertEqual(unpinned.columns.map(\.id), ["甲"])
        XCTAssertFalse(unpinned.rows.contains { $0.id == .named("變調") })
    }

    func testMissingAndUnlabelledTonesDoNotImplySharedCategory() {
        let raw = #"{"1":["33","1","","",""]}"#
        let matrix = Matrix(names: ["甲", "乙", "丙"], reference: nil, tables: [
            "甲": table("甲", tones: raw), "乙": table("乙", tones: raw), "丙": table("丙", tones: "unknown")
        ])
        XCTAssertEqual(matrix.rows.map(\.id), [.local(point: "甲", code: "1"), .local(point: "乙", code: "1")])
        XCTAssertTrue(matrix.columns[2].values.isEmpty)
        XCTAssertNil(matrix.columns[1].values[matrix.rows[0].id])
        XCTAssertNil(matrix.rows[0].id.name)
    }

    @MainActor func testPNGIncludesOffscreenLocations() throws {
        let names = (0..<14).map { "點\($0)" }
        let raw = try XCTUnwrap(a.metadata?["聲調"])
        let source = Dictionary(uniqueKeysWithValues: names.map { ($0, table($0, tones: raw)) })
        let matrix = Matrix(names: names, reference: nil, tables: source)
        let image = try XCTUnwrap(UIImage(data: matrix.png(colors: []))?.cgImage)
        XCTAssertGreaterThan(image.width, 3000)
        XCTAssertLessThanOrEqual(image.width, 8192)
        XCTAssertGreaterThan(image.height, 800)
        XCTAssertTrue(Matrix(names: [], reference: nil, tables: [:]).png(colors: []).isEmpty)
    }
}
