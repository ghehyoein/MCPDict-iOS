import XCTest
@testable import MCPDictIOS

final class MapLayerCacheTests: XCTestCase {
    func testUnmatchedPointsAreNameOnlyAndFollowToggleAcrossLayerSwitches() async throws {
        func point(_ name: String, _ longitude: Double) -> TablePackage {
            TablePackage(id: name, name: name, fullName: name, atlas: [], dictionary: [], administrative: [],
                         source: "", sourceCommit: "", recordCount: 0, size: 0, sha256: "",
                         url: URL(string: "https://github.com/osfans/MCPDict")!, metadata: [:],
                         location: TableLocation(longitude: longitude, latitude: 29))
        }
        let a = point("甲", 100), b = point("乙", 120)
        let cache = MapLayerCache()
        let order = MapLayerCache.Order(revision: 1, kind: .language, grouping: .atlas)
        let names: Set<String> = ["甲", "乙"]
        for mode in SearchMode.allCases {
            let line = MapSearchResult.Line(text: "中", pronunciation: "a1", note: "原註")
            let input = MapProjection(group: ["甲": [line]], mode: mode, tableByName: ["甲": a, "乙": b],
                                      colorGrouping: .atlas, colors: ["乙": "#AA7733"], toneStyle: "hidden",
                                      pitchStyle: "hidden", noteMode: .always)
            var search = MapLayerCache.Search(submission: UUID(), character: "中", formats: "", tone: "hidden",
                                              pitch: "hidden", notes: .always)
            func layer(_ display: ToneMapDisplay? = nil) async throws -> MapLayer {
                try await cache.layer(input: input, tables: [a,b], orderKey: order, names: names,
                                      search: search, display: display, options: MapToneOptions(), comparing: nil)
            }
            let both = try await layer()
            XCTAssertEqual(both.points.count, 2)
            let miss = try XCTUnwrap(both.points.first { $0.name == "乙" })
            XCTAssertTrue(miss.reading.isEmpty)
            XCTAssertNil(miss.toneParts)
            XCTAssertNil(miss.opensReading)
            XCTAssertEqual(miss.color, "#AA7733")
            search.showUnmatched = false
            let hits = try await layer()
            XCTAssertEqual(hits.points.map(\.name), ["甲"])
            let grid = try await layer(ToneMapDisplay())
            XCTAssertEqual(grid.points.count, 2)
            let restored = try await layer()
            XCTAssertEqual(restored.revision, hits.revision)
            search.showUnmatched = true
            let reset = try await layer()
            XCTAssertEqual(reset.points, both.points)
        }
    }

    func testFullCatalogSearchPatternAndRestore() async throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "BundledTables"))
        let tables = try JSONDecoder().decode(TableCatalog.self, from: Data(contentsOf: url)).tables.filter { $0.location?.valid == true }
        let byName = Dictionary(tables.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let names = Set(byName.keys)
        XCTAssertGreaterThan(names.count, 2000)
        let group = byName.mapValues { _ in [MapSearchResult.Line(text: "a1", pronunciation: "a1", note: "原註")] }
        var input = MapProjection(group: group, mode: .character, tableByName: byName, colorGrouping: .atlas,
                                  colors: [:], toneStyle: "hidden", pitchStyle: "hidden", noteMode: .always)
        let order = MapLayerCache.Order(revision: 1, kind: .language, grouping: .atlas)
        let search = MapLayerCache.Search(submission: UUID(), character: "一", formats: "", tone: "hidden",
                                          pitch: "hidden", notes: .always)
        let cache = MapLayerCache()
        func resolve(_ display: ToneMapDisplay? = nil, subset: Set<String>? = nil) async throws -> MapLayer {
            try await cache.layer(input: input, tables: tables, orderKey: order, names: subset ?? names,
                                  search: search, display: display, options: MapToneOptions(), comparing: nil)
        }
        let read = try await resolve()
        XCTAssertEqual(read.points.count, names.count)
        XCTAssertTrue(read.points.allSatisfy { $0.reading.contains("原註") })
        for turn in 1...3 {
            let start = Date()
            let grid = try await resolve(ToneMapDisplay())
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertTrue(grid.showsPatterns)
            XCTAssertTrue(grid.points.allSatisfy { $0.tonePattern != nil })
            XCTAssertEqual(grid.points.map(\.id), read.points.map(\.id))
            XCTAssertTrue(grid.categories.contains("陰上"))
            let category = try await resolve(ToneMapDisplay(mode: .category, focus: "陰上"))
            XCTAssertEqual(category.points.count, names.count)
            XCTAssertTrue(category.points.allSatisfy { $0.tonePattern?.highlight == "陰上" && !$0.reading.isEmpty })
            let back = Date()
            let restored = try await resolve()
            XCTAssertEqual(read.revision, restored.revision)
            print("MAP_LAYER turn=\(turn) count=\(names.count) grid_seconds=\(elapsed) restore_seconds=\(Date().timeIntervalSince(back))")
        }
        let sample = try XCTUnwrap(read.points.first?.name)
        input.colors = [sample: "#AA7733"]
        let recolored = try await resolve()
        XCTAssertNotEqual(read.revision, recolored.revision)
        XCTAssertEqual(recolored.points.first?.color, "#AA7733")
        let one = try await resolve(subset: [sample])
        XCTAssertEqual(one.points.map(\.name), [sample])
        await cache.clear()
        let recovered = try await resolve(subset: [sample])
        XCTAssertNotEqual(recovered.revision, one.revision)
        XCTAssertEqual(recovered.points, one.points)
    }
}
