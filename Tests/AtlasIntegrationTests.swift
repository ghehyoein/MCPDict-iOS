import XCTest
@testable import MCPDictIOS

// Exercise the public word-list endpoint with the actual iOS transport and
// verify persistence in an isolated database, including the last partial page.
final class AtlasIntegrationTests: XCTestCase {
    func testPublicAtlasDownloadAndReopen() async throws {
        let catalog = try await WordFeed.catalog(.atlas)
        let sorted = catalog.filter { ($0.count ?? 0) > 0 }.sorted { ($0.count ?? 0) < ($1.count ?? 0) }
        let small = try XCTUnwrap(sorted.first)
        let paged = try XCTUnwrap(sorted.first { ($0.count ?? 0) > 200 })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        for point in [small, paged] {
            print("ATLAS downloading \(point.name), catalog count \(point.count ?? 0)")
            let (downloaded, rows) = try await WordFeed.fetch(point) { _ in }
            XCTAssertFalse(rows.isEmpty)
            try await WordStore(url: url).replace(downloaded, rows: rows)
            let reopened = WordStore(url: url)
            let local = try await reopened.installed()
            XCTAssertEqual(local.first { $0.id == point.id }?.count, rows.count)
            let query = WordQuery(tables: [point.name], pointNames: [point.id: point.name])
            let result = try await reopened.search(query, limit: 1)
            XCTAssertEqual(result.total, rows.count)
            XCTAssertFalse(result.entries.isEmpty)
            print("ATLAS reopened \(point.name), local count \(result.total)")
        }
    }
}
