import XCTest
@testable import MCPDictIOS

final class WithdrawnTableStoreTests: XCTestCase {
    private func package(_ id: Int, _ name: String) -> TablePackage {
        TablePackage(id: String(format: "%024x", id), name: name, fullName: name + "語",
                     atlas: [], dictionary: [], administrative: [], source: "test",
                     sourceCommit: String(repeating: "a", count: 40), recordCount: 1, size: 100,
                     sha256: String(repeating: "b", count: 64),
                     url: URL(string: "https://github.com/example/data/releases/download/test/\(id).db")!,
                     metadata: ["檔案": "原稿\(id)"])
    }

    private func fixture() throws -> (URL, URL, [TablePackage], DictionaryRepository, TableStore) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = dir.appendingPathComponent("Tables")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let archive = dir.appendingPathComponent("Deleted/字表 # ? %.sqlite")
        let file = root.appendingPathComponent(UUID().uuidString + ".db")
        let db = try SQLiteConnection(url: file, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋)")
        _ = try db.rows("CREATE VIRTUAL TABLE info USING fts5(簡稱, 語言, 檔案)")
        _ = try db.rows("CREATE VIRTUAL TABLE mcpdict USING fts5(漢字, 資料)")
        _ = try db.rows("INSERT INTO mcpdict(rowid,漢字,資料) VALUES(7,'中','參考資料')")
        let tables = [package(1, "甲-乙"), package(2, "甲 乙"), package(3, "☆")]
        for (i, table) in tables.enumerated() {
            _ = try db.rows("INSERT INTO langs VALUES ('中 忠',?,?,?)", [table.name, "a\(i)", "原註\t\(i)"])
            _ = try db.rows("INSERT INTO info VALUES (?,?,?)", [table.name, table.fullName, "原稿\(i + 1)"])
        }
        let state = TableInstallation(catalogVersion: "legacy", tables: tables, databaseFile: file.lastPathComponent)
        try JSONEncoder().encode(state).write(to: root.appendingPathComponent("index.json"))
        let repo = DictionaryRepository()
        let store = TableStore(repository: repo, root: root, bundledRoot: nil) { _ in
            XCTFail("Offline operation attempted a download")
            throw CancellationError()
        }
        return (root, archive, tables, repo, store)
    }

    func testLegacyBatchRestoresOnlySelectedLanguagesAndKeepsLaterData() async throws {
        let (root, archive, tables, repo, store) = try fixture()
        let ids: Set<String> = [tables[0].id, tables[2].id]
        let saved = try await store.backupWithdrawn(ids, to: archive)
        XCTAssertEqual(saved, [tables[0], tables[2]])
        let backup = try SQLiteConnection(url: archive)
        XCTAssertEqual(try backup.rows("SELECT 語言 FROM langs ORDER BY rowid").compactMap { $0["語言"] }, ["甲-乙", "☆"])
        let before = try await repo.searchAllCharacters("中", language: "")
        XCTAssertEqual(before.count, 3)
        let remaining = try await store.remove(selected: ids)
        XCTAssertEqual(remaining.tables, [tables[1]])
        do {
            let active = try SQLiteConnection(url: root.appendingPathComponent(try XCTUnwrap(remaining.databaseFile)), readOnly: false)
            // A subsequent download can reuse an archived row ID.
            _ = try active.rows("INSERT INTO langs(rowid,字組,語言,讀音,註釋) VALUES(3,'新','甲 乙','b','新增')")
            _ = try active.rows("UPDATE mcpdict SET 資料='較新參考資料' WHERE rowid=7")
        }
        let restored = try await store.restoreWithdrawn(saved, from: archive)
        XCTAssertEqual(restored.tables, tables)
        XCTAssertEqual(restored.catalogVersion, "legacy")
        let db = try SQLiteConnection(url: root.appendingPathComponent(try XCTUnwrap(restored.databaseFile)))
        XCTAssertEqual(try db.rows("SELECT 檔案 FROM info ORDER BY 檔案").compactMap { $0["檔案"] }, ["原稿1", "原稿2", "原稿3"])
        XCTAssertEqual(try db.rows("SELECT 資料 FROM mcpdict WHERE rowid=7").first?["資料"], "較新參考資料")
        let after = try await repo.searchAllCharacters("中", language: "")
        XCTAssertEqual(Set(after.map(ReadingContentKey.init)), Set(before.map(ReadingContentKey.init)))
        let fresh = try await repo.searchAllCharacters("新", language: "")
        XCTAssertEqual(fresh.map(\.id), [3])
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
    }

    func testRestoreAfterEmptyingAndRestartingKeepsArchiveAndRowIDs() async throws {
        let (root, archive, tables, repo, store) = try fixture()
        let ids = Set(tables.map(\.id))
        let saved = try await store.backupWithdrawn(ids, to: archive)
        let bytes = try Data(contentsOf: archive)
        let before = try await repo.searchAllCharacters("中", language: "")
        let empty = try await store.remove(selected: ids)
        XCTAssertNil(empty.databaseFile)
        let freshRepo = DictionaryRepository()
        let freshStore = TableStore(repository: freshRepo, root: root, bundledRoot: nil)
        let result = try await freshStore.restoreWithdrawn(saved, from: archive)
        XCTAssertEqual(result.tables, tables)
        XCTAssertEqual(try Data(contentsOf: archive), bytes)
        let restarted = TableStore(repository: freshRepo, root: root, bundledRoot: nil)
        let reloaded = try await restarted.restore()
        XCTAssertEqual(reloaded?.databaseFile, result.databaseFile)
        let after = try await freshRepo.searchAllCharacters("中", language: "")
        XCTAssertEqual(after, before)
    }

    func testConflictsAndIncompleteBatchKeepLiveInstallation() async throws {
        let (root, archive, tables, repo, store) = try fixture()
        let saved = try await store.backupWithdrawn([tables[0].id], to: archive)
        let remaining = try await store.remove(selected: [tables[0].id])
        let index = root.appendingPathComponent("index.json")
        let pointer = try Data(contentsOf: index)
        for conflict in [package(2, "甲-乙"), package(1, "甲 乙")] {
            do {
                _ = try await store.restoreWithdrawn([conflict], from: archive)
                XCTFail("Existing ID or name must block the restore")
            } catch let error as DictionaryFailure {
                XCTAssertEqual(error.message, ui("已有同名資料，請先處理後再還原。"))
            }
        }
        let db = try SQLiteConnection(url: archive, readOnly: false)
        _ = try db.rows("DELETE FROM langs")
        do {
            _ = try await store.restoreWithdrawn(saved, from: archive)
            XCTFail("An empty backup must not enter the live installation")
        } catch is DictionaryFailure {}
        XCTAssertEqual(try Data(contentsOf: index), pointer)
        let current = try await store.restore()
        XCTAssertEqual(current?.databaseFile, remaining.databaseFile)
        let rows = try await repo.searchAllCharacters("中", language: "")
        XCTAssertEqual(Set(rows.map(\.language)), ["甲 乙", "☆"])
    }
}
