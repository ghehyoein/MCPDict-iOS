import XCTest
@testable import MCPDictIOS

final class RecentTables112Tests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var index: URL { root.appendingPathComponent("recent-deletions.json") }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    @MainActor func testWordBatchPersistsAcrossRestartAndConflictThenRestores() async throws {
        let store = WordStore(url: root.appendingPathComponent("words.sqlite"))
        let tables = ["甲", "乙"].map { WordTable(source: .mcp, name: $0, location: nil, area: "") }
        let ids = Set(tables.map(\.id))
        for table in tables { try await store.replace(table, rows: [["字", "a", "義", "p"]]) }
        let recent = RecentDeletions(url: index)
        try await recent.removing(ids, kind: .words) { files in
            try await store.backupWithdrawn(individually: files)
        } delete: {
            let item = try XCTUnwrap(recent.items.first)
            XCTAssertTrue(recent.operating.contains(item.id))
            XCTAssertTrue(recent.files(for: item.id).exists)
            try recent.remove(item.id)
            XCTAssertEqual(recent.items.count, 2)
            try await store.remove(ids)
        }
        let empty = try await store.installed()
        XCTAssertTrue(empty.isEmpty)
        let reopened = RecentDeletions(url: index)
        XCTAssertEqual(reopened.items.compactMap { $0.batch?.names.first }, ["甲", "乙"].sorted())
        let record = try XCTUnwrap(reopened.items.first { $0.batch?.names == ["甲"] })
        let sibling = try XCTUnwrap(reopened.items.first { $0.batch?.names == ["乙"] })
        XCTAssertEqual(record.batch?.kind, .words)
        XCTAssertNotEqual(record.id, sibling.id)
        XCTAssertEqual(record.date, sibling.date)
        let files = reopened.files(for: record.id)
        try await store.replace(tables[0], rows: [["新", "s", "", ""]])
        do {
            try await reopened.restoring(record, kind: .words) { try await store.restoreWithdrawn(from: $0.database) }
            XCTFail("Conflicting restore should fail")
        } catch is DictionaryFailure {}
        XCTAssertTrue(reopened.operating.isEmpty)
        XCTAssertTrue(files.exists)
        XCTAssertEqual(RecentDeletions(url: index).items.count, 2)
        try await reopened.restoring(sibling, kind: .words) { try await store.restoreWithdrawn(from: $0.database) }
        let partial = try await store.search(WordQuery())
        XCTAssertEqual(Set(partial.entries.map(\.head)), ["新", "字"])
        XCTAssertFalse(reopened.files(for: sibling.id).exists)
        XCTAssertTrue(files.exists)
        XCTAssertEqual(RecentDeletions(url: index).items.map(\.id), [record.id])
        try await store.remove([tables[0].id])
        try await reopened.restoring(record, kind: .words) { try await store.restoreWithdrawn(from: $0.database) }
        let restored = try await store.installed()
        XCTAssertEqual(Set(restored.map(\.id)), ids)
        XCTAssertFalse(files.exists)
        XCTAssertTrue(RecentDeletions(url: index).items.isEmpty)
    }

    @MainActor func testLegacyWordBatchIsSeparatedWithoutResettingExpiryOrLosingSiblings() async throws {
        let store = WordStore(url: root.appendingPathComponent("words.sqlite"))
        let tables = ["甲", "乙"].map { WordTable(source: .mcp, name: $0, location: nil, area: "") }
        let ids = Set(tables.map(\.id))
        for table in tables { try await store.replace(table, rows: [[table.name, "a", "", ""]]) }
        let recent = RecentDeletions(url: index)
        let oldDate = Date().addingTimeInterval(-27 * 86400)
        let legacy = DeletedCollection(date: oldDate, title: "已撤詞表",
            batch: DeletedTableBatch(kind: .words, names: tables.map(\.name).sorted()))
        let source = recent.files(for: legacy.id)
        _ = try await store.backupWithdrawn(ids, to: source.database)
        try recent.add(legacy)
        let newer = DeletedCollection(title: "生字本", notebook: NotebookArchive())
        try recent.add(newer)
        try await store.remove(ids)
        let reopened = RecentDeletions(url: index)
        try await reopened.separateBatch(legacy)
        try await reopened.separateBatch(legacy)
        XCTAssertFalse(source.exists)
        let migrated = RecentDeletions(url: index)
        XCTAssertEqual(migrated.items.first?.id, newer.id)
        XCTAssertEqual(migrated.items.count, 3)
        let first = try XCTUnwrap(migrated.items.first { $0.batch?.names == ["甲"] })
        let second = try XCTUnwrap(migrated.items.first { $0.batch?.names == ["乙"] })
        XCTAssertEqual(first.date, oldDate)
        XCTAssertEqual(second.date, oldDate)
        try migrated.remove(first.id)
        XCTAssertFalse(migrated.files(for: first.id).exists)
        XCTAssertTrue(migrated.files(for: second.id).exists)
        try await migrated.restoring(second, kind: .words) { try await store.restoreWithdrawn(from: $0.database) }
        let result = try await store.search(WordQuery())
        XCTAssertEqual(result.entries.map(\.head), ["乙"])
        XCTAssertEqual(RecentDeletions(url: index).items.map(\.id), [newer.id])
    }

    @MainActor func testBadLegacyManifestKeepsOriginalArchiveAndNoPartialEntries() async throws {
        let recent = RecentDeletions(url: index)
        let store = WordStore(url: root.appendingPathComponent("words.sqlite"))
        let tables = ["甲", "乙"].map { WordTable(source: .mcp, name: $0, location: nil, area: "") }
        for table in tables { try await store.replace(table, rows: [[table.name, "a", "", ""]]) }
        let legacy = DeletedCollection(title: "已撤詞表", batch: DeletedTableBatch(kind: .words, names: ["甲", "丙"]))
        let source = recent.files(for: legacy.id)
        _ = try await store.backupWithdrawn(Set(tables.map(\.id)), to: source.database)
        let before = try Data(contentsOf: source.database)
        try recent.add(legacy)
        do {
            try await recent.separateBatch(legacy)
            XCTFail("The replacement index should never use mismatched names")
        } catch is DictionaryFailure {}
        XCTAssertTrue(recent.operating.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.directory.deletingLastPathComponent().path),
                       [legacy.id.uuidString])
        XCTAssertEqual(RecentDeletions(url: index).items.map(\.id), [legacy.id])
        XCTAssertEqual(try Data(contentsOf: source.database), before)
    }

    @MainActor func testIncompleteBackupAndFailedDeleteCleanUpAndSkipOrdinaryTables() async throws {
        let recent = RecentDeletions(url: index)
        var file: DeletedTableFiles?
        var count = 0
        do {
            try await recent.removing(["1", "2"], kind: .characters) { files in
                let first = try XCTUnwrap(files["1"])
                file = first
                try Data([1]).write(to: first.database)
                return ["1": "甲"]
            } delete: { count += 1 }
            XCTFail("Incomplete backup should stop deletion")
        } catch is DictionaryFailure {}
        XCTAssertEqual(count, 0)
        XCTAssertEqual(file?.exists, false)
        do {
            try await recent.removing(["1"], kind: .characters) { files in
                let first = try XCTUnwrap(files["1"])
                file = first
                try Data([1]).write(to: first.database)
                return ["1": "甲"]
            } delete: { () async throws -> Void in throw CancellationError() }
            XCTFail("Failed removal must not leave a deletion record")
        } catch is CancellationError {}
        XCTAssertEqual(file?.exists, false)
        XCTAssertTrue(recent.operating.isEmpty)
        XCTAssertTrue(RecentDeletions(url: index).items.isEmpty)
        try await recent.removing([], kind: .words) { _ in
            XCTFail("Ordinary removal should not make an archive")
            return [:]
        } delete: { count += 1 }
        XCTAssertEqual(count, 1)
        XCTAssertTrue(recent.items.isEmpty)
    }

    @MainActor func testExpiryAndPermanentDeletionClearOnlyTheirOwnFiles() async throws {
        let recent = RecentDeletions(url: index)
        let batch = DeletedTableBatch(kind: .characters, names: ["甲"])
        let expired = DeletedCollection(date: Date().addingTimeInterval(-31 * 86400), title: "已撤字表", batch: batch)
        let retained = DeletedCollection(date: Date().addingTimeInterval(-29 * 86400), title: "已撤字表", batch: batch)
        let book = DeletedCollection(title: "生字本", notebook: NotebookArchive())
        try recent.add(book)
        for item in [retained, expired] {
            let files = recent.files(for: item.id)
            try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
            try Data([1]).write(to: files.database)
            try recent.add(item)
        }
        let reopened = RecentDeletions(url: index)
        XCTAssertFalse(reopened.files(for: expired.id).exists)
        XCTAssertTrue(reopened.files(for: retained.id).exists)
        try reopened.remove(retained.id)
        XCTAssertFalse(reopened.files(for: retained.id).exists)
        XCTAssertEqual(RecentDeletions(url: index).items.map(\.id), [book.id])
    }

    @MainActor func testUnreadableIndexNeverLosesFilesOrDeletesLiveTables() async throws {
        let files = RecentDeletions(url: index).files(for: UUID())
        try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
        try Data([1]).write(to: files.database)
        try Data("broken".utf8).write(to: index)
        let recent = RecentDeletions(url: index)
        XCTAssertTrue(files.exists)
        do {
            try await recent.removing(["a"], kind: .words) { _ in
                XCTFail("Should not start a backup")
                return [:]
            } delete: { XCTFail("Should not delete anything") }
            XCTFail("Unreadable manifest should stop deletion")
        } catch is DecodingError {}
        XCTAssertTrue(files.exists)
    }
}
