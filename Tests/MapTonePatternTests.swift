import UIKit
import XCTest
@testable import MCPDictIOS

final class MapTonePatternTests: XCTestCase {
    private func fixture() -> MapTonePattern {
        MapTonePattern([
            MapTone(id: "1", name: "陰平", pitch: "55"),
            MapTone(id: "2", name: "陽平", pitch: "21"),
            MapTone(id: "3", name: "上", pitch: "35"),
            MapTone(id: "5", name: "陰去", pitch: "33"),
            MapTone(id: "6", name: "陽去", pitch: "22"),
            MapTone(id: "7a", name: "上陰入", pitch: "5"),
            MapTone(id: "7b", name: "下陰入", pitch: "3"),
            MapTone(id: "8", name: "陽入", pitch: "2"),
            MapTone(id: "9", name: "變調", pitch: "43"),
            MapTone(id: "10", name: "變調", pitch: "55"),
            MapTone(id: "0", name: "輕聲", pitch: "")
        ])
    }

    func testSplitAndRepeatedLabels() throws {
        var pattern = fixture()
        let grid = MapToneGrid(pattern: pattern, scale: .full)
        guard case let .table(columns, foot) = grid.layout else { return XCTFail("Missing tonal inventory") }
        XCTAssertEqual(columns.yin[3].map(\.name), ["上陰入", "下陰入"])
        XCTAssertEqual(columns.yin[3].map(\.qualifier), ["上", "下"])
        XCTAssertEqual(columns.yang[3].map(\.pitch), ["2"])
        XCTAssertEqual(columns.single[1].map(\.name), ["上"])
        XCTAssertTrue(columns.yin[1].isEmpty && columns.yang[1].isEmpty)
        XCTAssertEqual(foot.map(\.label), ["變調", "變調", "輕聲"])
        XCTAssertEqual(foot.map(\.value), ["43", "55", "—"])
        pattern.options.showExtras = false
        XCTAssertEqual(pattern.visibleTones.count, 8)
        guard case let .count(count) = MapToneGrid(pattern: pattern, scale: .overview).layout else {
            return XCTFail("Summary count missing")
        }
        XCTAssertEqual(count, 8)
        pattern.mode = .category
        pattern.highlight = "變調"
        XCTAssertEqual(pattern.visibleTones.map(\.pitch), ["43", "55"])
        pattern.highlight = "陰入"
        XCTAssertTrue(pattern.visibleTones.isEmpty)
        pattern.highlight = "陰上"
        XCTAssertTrue(pattern.visibleTones.isEmpty)
        let json = try JSONEncoder().encode(pattern)
        XCTAssertEqual(try JSONDecoder().decode(MapTonePattern.self, from: json), pattern)
    }

    func testUnlabelledTonesCannotMatchAnEmptyCategory() {
        var pattern = MapTonePattern([MapTone(id: "7", name: "", pitch: "5")])
        XCTAssertEqual(pattern.visibleTones.map(\.label), ["7"])
        pattern.mode = .category
        XCTAssertTrue(pattern.visibleTones.isEmpty)
        pattern.mode = .grid
        pattern.options.showExtras = false
        XCTAssertTrue(pattern.visibleTones.isEmpty)
        let classified = MapTonePattern([MapTone(id: "7", name: "隂入", pitch: "5"),
                                         MapTone(id: "7a", name: "舒陰入", pitch: "3")])
        XCTAssertEqual(classified.cells.map(\.name), ["隂入", "舒陰入"])
        XCTAssertEqual(classified.cells.map(\.row), [.yin, .yin])
    }

    func testOnlyGridAndCategoryAndMatchDerivedRegister() {
        XCTAssertEqual(MapToneMode.allCases, [.grid, .category])
        var pattern = MapTonePattern([
            MapTone(id: "a", name: "上", pitch: "35", number: "3"),
            MapTone(id: "b", name: "上", pitch: "13", number: "4")
        ])
        let grid = MapToneGrid(pattern: pattern, scale: .full)
        guard case let .table(columns, _) = grid.layout else { return XCTFail("Missing grid") }
        XCTAssertEqual(columns.yin[1].map(\.pitch), ["35"])
        XCTAssertEqual(columns.yang[1].map(\.pitch), ["13"])
        pattern.mode = .category
        pattern.highlight = "陰上"
        XCTAssertEqual(pattern.visibleTones.map(\.name), ["上"])
        XCTAssertEqual(pattern.visibleTones.map(\.pitch), ["35"])
        pattern.highlight = "陽上"
        XCTAssertEqual(pattern.visibleTones.map(\.pitch), ["13"])
    }

    @MainActor func testReusedNumberGlyphsFollowCurrentColor() throws {
        var pattern = MapTonePattern([MapTone(id: "1", name: "陰平", pitch: "55")])
        pattern.mode = .category
        pattern.highlight = "陰平"
        pattern.options.showLabels = false
        pattern.options.showCurves = false
        pattern.options.colorByContour = false
        func image(_ hex: String) throws -> Data {
            pattern.options.yinHex = hex
            let grid = MapToneGrid(pattern: pattern, scale: .full)
            let image = UIGraphicsImageRenderer(size: grid.size).image {
                grid.draw(in: $0.cgContext, bounds: CGRect(origin: .zero, size: grid.size))
            }
            return try XCTUnwrap(image.pngData())
        }
        let red = try image("#FF0000")
        let blue = try image("#0000FF")
        XCTAssertNotEqual(red, blue)
    }

    func testContourShapesAndSettings() {
        let cases: [(String, MapContour)] = [
            ("5", .level), ("555", .level), ("224", .rising), ("511", .falling),
            ("2113", .dipping), ("2441", .peaking), ("2532", .peaking), ("2313", .other),
            ("", .other), ("33 / 21", .other), ("224-53", .other), ("53?", .other)
        ]
        for (pitch, shape) in cases { XCTAssertEqual(MapContour(pitch), shape, pitch) }
        var settings = MapToneOptions()
        settings.contourHex["升調"] = "#112233"
        settings.yinHex = "#A1B2C3"
        settings.yangHex = "001122"
        settings.fontSize = 19
        settings.autoScale = false
        let loaded = MapToneOptions.load(settings.encoded)
        XCTAssertEqual(loaded, settings)
        XCTAssertTrue(loaded.color(.rising).isEqual(TableColors.uiColor("#112233")))
        XCTAssertTrue(loaded.yin.isEqual(TableColors.uiColor("#A1B2C3")))
        XCTAssertTrue(loaded.yang.isEqual(TableColors.uiColor("#001122")))
        XCTAssertEqual(MapToneOptions.load(""), MapToneOptions())
    }

    func testZoomAndSourceClassPreservation() {
        var pattern = fixture()
        XCTAssertEqual(MapToneScale.full.adjusted(metersPerPoint: 100, points: 800), .full)
        XCTAssertEqual(MapToneScale.full.adjusted(metersPerPoint: 500, points: 800), .compact)
        XCTAssertEqual(MapToneScale.compact.adjusted(metersPerPoint: 1700, points: 800), .overview)
        XCTAssertEqual(MapToneScale.overview.adjusted(metersPerPoint: 1500, points: 800), .overview)
        XCTAssertEqual(MapToneScale.overview.adjusted(metersPerPoint: 1500, points: 1), .full)
        let small = MapToneGrid(pattern: pattern, scale: .overview)
        let medium = MapToneGrid(pattern: pattern, scale: .compact)
        let large = MapToneGrid(pattern: pattern, scale: .full)
        XCTAssertLessThan(small.size.height, medium.size.height)
        XCTAssertLessThan(medium.size.height, large.size.height)
        pattern.options.autoScale = false
        XCTAssertEqual(MapToneGrid(pattern: pattern, scale: .overview).size, large.size)
        pattern = MapTonePattern([MapTone(id: "1", name: "陰入", pitch: "213"),
                                  MapTone(id: "2", name: "陽入", pitch: "213"),
                                  MapTone(id: "3", name: "陰入", pitch: "51-42")])
        pattern.mode = .grid
        pattern.options.showExtras = false
        XCTAssertEqual(pattern.visibleTones.map(\.pitch), ["213", "213", "51-42"])
        XCTAssertTrue(pattern.visibleTones[2].levels.isEmpty)
    }

    @MainActor func testDrawAllScalesAndReuseWithoutLabel() {
        var pattern = fixture()
        for mode in MapToneMode.allCases {
            pattern.mode = mode
            pattern.highlight = mode == .category ? "變調" : ""
            for scale in [MapToneScale.full, .compact, .overview] {
                let grid = MapToneGrid(pattern: pattern, scale: scale)
                let image = UIGraphicsImageRenderer(size: grid.size).image {
                    grid.draw(in: $0.cgContext, bounds: CGRect(origin: .zero, size: grid.size))
                }
                XCTAssertNotNil(image.cgImage)
            }
        }
        pattern.options.showNames = false
        var point = DialectPoint(id: "a", name: "例", longitude: 113, latitude: 23, color: "#007788",
                                 reading: "43 / 55", tonePattern: pattern, opensReading: true)
        let view = LabelAnnotationView(annotation: nil, reuseIdentifier: "pattern-test")
        view.configure(point, fontSize: 16) {}
        XCTAssertEqual(view.accessibilityElements?.count, 1)
        let hidden = view.bounds.height
        XCTAssertNil(view.readingView)
        point.tonePattern?.options.showNames = true
        view.configure(point, fontSize: 16) {}
        XCTAssertGreaterThan(view.bounds.height, hidden)
        XCTAssertEqual(view.accessibilityElements?.count, 2)
    }
}
