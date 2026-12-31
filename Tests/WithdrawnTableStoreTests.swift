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

    private func fixture(indexed: Bool = true) throws -> (URL, URL, [TablePackage], DictionaryRepository, TableStore) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = dir.appendingPathComponent("Tables")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let archive = dir.appendingPathComponent("Deleted/字表 # ? %.sqlite")
        let file = root.appendingPathComponent(UUID().uuidString + ".db")
        let db = try SQLiteConnection(url: file, readOnly: false)
        let language = indexed ? "語言" : "語言 UNINDEXED"
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, \(language), 讀音, 註釋)")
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

    func testIndividualArchivesAllowIndependentRestoreAndPermanentRemoval() async throws {
        let (root, archive, tables, _, store) = try fixture()
        let destinations = Dictionary(uniqueKeysWithValues: tables.map { table in
            (table.id, DeletedTableFiles(directory: archive.appendingPathComponent(table.id)))
        })
        let names = try await store.backupWithdrawn(individually: destinations)
        XCTAssertEqual(names, Dictionary(uniqueKeysWithValues: tables.map { ($0.id, $0.name) }))
        _ = try await store.remove(selected: Set(destinations.keys))
        destinations[tables[2].id]?.discard()
        let repo = DictionaryRepository()
        let restarted = TableStore(repository: repo, root: root, bundledRoot: nil)
        for index in [1, 0] {
            let table = tables[index]
            let files = try XCTUnwrap(destinations[table.id])
            let saved = try await files.loadTables()
            XCTAssertEqual(saved, [table])
            _ = try await restarted.restoreWithdrawn(saved, from: files.database)
            files.discard()
            let rows = try await repo.searchAllCharacters("中", language: "")
            XCTAssertEqual(Set(rows.map(\.language)), Set(tables[index...1].map(\.name)))
            XCTAssertEqual(rows.first { $0.language == table.name }?.note, "原註\t\(index)")
        }
    }

    func testSplitLegacyBackupKeepsSourceAndSeparatesExactNames() async throws {
        let (_, archive, tables, repo, store) = try fixture(indexed: false)
        let source = DeletedTableFiles(directory: archive)
        let ids = Set(tables.map(\.id))
        let saved = try await store.backupWithdrawn(ids, to: source.database)
        try await source.saveTables(saved)
        _ = try await store.remove(selected: ids)
        let original = try Data(contentsOf: source.database)
        let destinations = tables.map { table in
            DeletedTableFiles(directory: archive.deletingLastPathComponent().appendingPathComponent(table.id))
        }
        let names = try await TableStore.splitWithdrawn(source, into: destinations)
        XCTAssertEqual(names, tables.map(\.name).sorted())
        XCTAssertEqual(try Data(contentsOf: source.database), original)
        for (name, files) in zip(names, destinations) {
            let packages = try await files.loadTables()
            XCTAssertEqual(packages, tables.filter { $0.name == name })
            let db = try SQLiteConnection(url: files.database)
            XCTAssertEqual(try db.rows("SELECT 語言 FROM langs").compactMap { $0["語言"] }, [name])
            XCTAssertEqual(try db.rows("SELECT 資料 FROM mcpdict").first?["資料"], "參考資料")
        }
        source.discard()
        let files = destinations[0]
        let packages = try await files.loadTables()
        _ = try await store.restoreWithdrawn(packages, from: files.database)
        let restoredNames = try await repo.languages()
        XCTAssertEqual(restoredNames, [names[0]])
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

    func testWithdrawnReadingWithMissingMetadataIsBackedUpAndRestoredOffline() async throws {
        let (root, archive, tables, repo, store) = try fixture()
        let initial = try await store.restore()
        let source = root.appendingPathComponent(try XCTUnwrap(initial?.databaseFile))
        let original = try SQLiteConnection(url: source, readOnly: false)
        _ = try original.rows("DELETE FROM info WHERE 簡稱=?", [tables[0].name])
        let saved = try await store.backupWithdrawn([tables[0].id], to: archive)
        XCTAssertTrue(try original.rows("SELECT 1 FROM info WHERE 簡稱=?", [tables[0].name]).isEmpty)
        let backup = try SQLiteConnection(url: archive)
        XCTAssertEqual(try backup.rows("SELECT 語言 FROM info").first?["語言"], tables[0].fullName)
        let remaining = try await store.remove(selected: [tables[0].id])
        // Deleting one table should not rebuild the entire legacy FTS index.
        let live = try SQLiteConnection(url: root.appendingPathComponent(try XCTUnwrap(remaining.databaseFile)))
        XCTAssertTrue(try live.needsStorageOptimization())
        _ = try await store.restoreWithdrawn(saved, from: archive)
        let names = try await repo.languages()
        XCTAssertEqual(Set(names), Set(tables.map(\.name)))
    }

    func testUnindexedLanguageColumnKeepsExactMatchesAcrossRestart() async throws {
        let (root, archive, tables, _, store) = try fixture(indexed: false)
        let saved = try await store.backupWithdrawn([tables[0].id], to: archive)
        _ = try await store.remove(selected: [tables[0].id])
        let repo = DictionaryRepository()
        let restarted = TableStore(repository: repo, root: root, bundledRoot: nil)
        let installed = try await restarted.restore()
        XCTAssertEqual(installed?.tables, Array(tables.dropFirst()))
        let rows = try await repo.searchAllCharacters("中", language: "")
        XCTAssertEqual(rows.map(\.language), ["甲 乙", "☆"])
        _ = try await restarted.restoreWithdrawn(saved, from: archive)
        let restored = try await repo.searchAllCharacters("中", language: "")
        XCTAssertEqual(restored.filter { $0.language == "甲-乙" }.map(\.note), ["原註\t0"])
    }

    func testBulkRemovalPreservesIndependentTables() async throws {
        let (root, _, tables, _, store) = try fixture()
        let initial = try await store.restore()
        let original = try SQLiteConnection(url: root.appendingPathComponent(try XCTUnwrap(initial?.databaseFile)), readOnly: false)
        _ = try original.rows("CREATE TABLE personal_data(value TEXT)")
        _ = try original.rows("INSERT INTO personal_data VALUES ('保留')")
        let remaining = try await store.remove(selected: Set(tables.dropFirst().map(\.id)))
        let live = try SQLiteConnection(url: root.appendingPathComponent(try XCTUnwrap(remaining.databaseFile)))
        XCTAssertEqual(try live.rows("SELECT value FROM personal_data").first?["value"], "保留")
        XCTAssertEqual(try live.rows("SELECT 語言 FROM langs").compactMap { $0["語言"] }, ["甲-乙"])
    }

    func testUnknownOnlineCountIsMeasuredAndPartialLossCannotBeRestored() async throws {
        let (root, archive, tables, repo, store) = try fixture()
        let initial = try await store.restore()
        let file = try XCTUnwrap(initial?.databaseFile)
        let original = tables[0]
        let online = TablePackage(id: original.id, name: original.name, fullName: original.fullName,
            atlas: [], dictionary: [], administrative: [], source: "test", sourceCommit: original.sourceCommit,
            recordCount: 0, size: original.size, sha256: original.sha256,
            url: URL(string: "https://raw.githubusercontent.com/osfans/MCPDict/\(original.sourceCommit)/tools/tables/output/")!
                .appendingPathComponent(original.name + ".tsv"),
            format: "upstream-tsv-v1", gitBlob: String(repeating: "c", count: 40))
        let state = TableInstallation(catalogVersion: "online", tables: [online] + Array(tables.dropFirst()), databaseFile: file)
        let index = root.appendingPathComponent("index.json")
        try JSONEncoder().encode(state).write(to: index, options: .atomic)
        let db = try SQLiteConnection(url: root.appendingPathComponent(file), readOnly: false)
        _ = try db.rows("INSERT INTO langs VALUES ('文',?,'a1','')", [online.name])
        let files = DeletedTableFiles(directory: archive)
        _ = try await store.backupWithdrawn(individually: [online.id: files])
        let saved = try await files.loadTables()
        XCTAssertEqual(saved.first?.recordCount, 2)
        _ = try await store.remove(selected: [online.id])
        let before = try Data(contentsOf: index)
        let copy = try SQLiteConnection(url: files.database, readOnly: false)
        _ = try copy.rows("DELETE FROM langs WHERE 字組='文'")
        XCTAssertEqual(try copy.rows("SELECT 語言 FROM langs").count, 1)
        do {
            _ = try await store.restoreWithdrawn(saved, from: files.database)
            XCTFail("A partially lost table must not replace the live installation")
        } catch is DictionaryFailure {}
        XCTAssertEqual(try Data(contentsOf: index), before)
        let current = try await repo.languages()
        XCTAssertEqual(Set(current), Set(tables.dropFirst().map(\.name)))
        XCTAssertTrue(files.exists)
    }

    func testMissingReadingsCannotPublishAnEmptyArchive() async throws {
        let (root, archive, tables, _, store) = try fixture()
        let initial = try await store.restore()
        let original = try SQLiteConnection(url: root.appendingPathComponent(try XCTUnwrap(initial?.databaseFile)), readOnly: false)
        _ = try original.rows("DELETE FROM langs WHERE 語言=?", [tables[0].name])
        do {
            _ = try await store.backupWithdrawn([tables[0].id], to: archive)
            XCTFail("Missing readings must not be silently discarded")
        } catch is DictionaryFailure {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
        let after = try await store.restore()
        XCTAssertEqual(after?.tables, tables)
        XCTAssertEqual(after?.databaseFile, initial?.databaseFile)
    }
}
