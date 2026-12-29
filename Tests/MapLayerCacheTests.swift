import XCTest
@testable import MCPDictIOS

final class MapLayerCacheTests: XCTestCase {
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
