import XCTest
@testable import MCPDictIOS

final class WithdrawnBundle112Tests: XCTestCase {
    // The old bundle includes 1900梅惠. A later catalog no longer publishes
    // that ID. Exercise the real bundled database and both on-disk indexes.
    @MainActor func testBundledWithdrawalSurvivesRestartAndRestoresAllReadingsOffline() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("Tables")
        let bundle = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("BundledTables")
        let trash = base.appendingPathComponent("recent-deletions.json")
        let repo = DictionaryRepository()
        let store = TableStore(repository: repo, root: root, bundledRoot: bundle)
        try await store.installBundledTablesIfNeeded()
        let initial = try await store.restore()
        let original = try XCTUnwrap(initial)
        let table = try XCTUnwrap(original.tables.first { $0.name == "1900梅惠" } ?? original.tables.first)
        let cached = await store.cachedCatalog()
        let catalog = try XCTUnwrap(cached)
        let updated = TableCatalog(schemaVersion: 1, version: "refresh", sourceRepository: catalog.sourceRepository,
                                   sourceCommit: String(repeating: "b", count: 40), scope: catalog.scope,
                                   tables: catalog.tables.filter { $0.id != table.id })
        try JSONEncoder().encode(updated).write(to: root.appendingPathComponent("catalog.json"), options: .atomic)
        let model = AppModel()
        model.catalog = await store.cachedCatalog()
        model.installed = original
        XCTAssertEqual(model.withdrawnTables, [table])
        func readings(_ installation: TableInstallation) throws -> [[String: String]] {
            let db = try SQLiteConnection(url: root.appendingPathComponent(try XCTUnwrap(installation.databaseFile)))
            return try db.rows("SELECT 字組,讀音,註釋 FROM langs WHERE langs MATCH ? AND 語言=? ORDER BY rowid",
                               ["語言 : \"\(table.name)\"", table.name])
        }
        let before = try readings(original)
        XCTAssertFalse(before.isEmpty)
        XCTAssertEqual(before.count, table.recordCount)
        let recent = RecentDeletions(url: trash)
        let ids: Set<String> = [table.id]
        model.installed = try await recent.removing(ids, kind: .characters) { files in
            let tables = try await store.backupWithdrawn(ids, to: files.database)
            try await files.saveTables(tables)
            return tables.map(\.name)
        } delete: {
            try await store.remove(selected: ids)
        }
        XCTAssertTrue(model.withdrawnTables.isEmpty)
        let live = DictionaryRepository()
        let reopened = TableStore(repository: live, root: root, bundledRoot: bundle)
        try await reopened.installBundledTablesIfNeeded()
        model.installed = try await reopened.restore()
        XCTAssertTrue(model.withdrawnTables.isEmpty)
        let remaining = try XCTUnwrap(model.installed)
        XCTAssertEqual(Set(remaining.tables), Set(original.tables).subtracting([table]))
        XCTAssertTrue(try readings(remaining).isEmpty)
        let names = try await live.languages()
        XCTAssertFalse(names.contains(table.name))
        let reloaded = RecentDeletions(url: trash)
        let record = try XCTUnwrap(reloaded.items.first)
        XCTAssertEqual(record.batch?.names, [table.name])
        try await reloaded.restoring(record, kind: .characters) { files in
            let tables = try await files.loadTables()
            model.installed = try await reopened.restoreWithdrawn(tables, from: files.database)
        }
        XCTAssertEqual(model.withdrawnTables, [table])
        let restored = try XCTUnwrap(model.installed)
        XCTAssertEqual(Set(restored.tables), Set(original.tables))
        XCTAssertTrue(try readings(restored) == before)
        XCTAssertTrue(RecentDeletions(url: trash).items.isEmpty)
        print("WITHDRAWN_BUNDLE restored \(table.name) \(before.count) readings, \(remaining.tables.count) other tables preserved")
    }
}
