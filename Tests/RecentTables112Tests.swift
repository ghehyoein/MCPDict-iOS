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
            try await store.backupWithdrawn(ids, to: files.database)
        } delete: {
            let item = try XCTUnwrap(recent.items.first)
            XCTAssertTrue(recent.operating.contains(item.id))
            XCTAssertTrue(recent.files(for: item.id).exists)
            try recent.remove(item.id)
            XCTAssertEqual(recent.items.count, 1)
            try await store.remove(ids)
        }
        let empty = try await store.installed()
        XCTAssertTrue(empty.isEmpty)
        let reopened = RecentDeletions(url: index)
        let record = try XCTUnwrap(reopened.items.first)
        XCTAssertEqual(record.batch?.kind, .words)
        XCTAssertEqual(record.batch?.names, ["甲", "乙"].sorted())
        let files = reopened.files(for: record.id)
        try await store.replace(tables[0], rows: [["新", "s", "", ""]])
        do {
            try await reopened.restoring(record, kind: .words) { try await store.restoreWithdrawn(from: $0.database) }
            XCTFail("Conflicting restore should fail")
        } catch is DictionaryFailure {}
        XCTAssertTrue(reopened.operating.isEmpty)
        XCTAssertTrue(files.exists)
        XCTAssertEqual(RecentDeletions(url: index).items.first?.id, record.id)
        try await store.remove([tables[0].id])
        try await reopened.restoring(record, kind: .words) { try await store.restoreWithdrawn(from: $0.database) }
        let restored = try await store.installed()
        XCTAssertEqual(Set(restored.map(\.id)), ids)
        XCTAssertFalse(files.exists)
        XCTAssertTrue(RecentDeletions(url: index).items.isEmpty)
    }

    @MainActor func testIncompleteBackupAndFailedDeleteCleanUpAndSkipOrdinaryTables() async throws {
        let recent = RecentDeletions(url: index)
        var file: DeletedTableFiles?
        var count = 0
        do {
            try await recent.removing(["1", "2"], kind: .characters) { files in
                file = files
                try Data([1]).write(to: files.database)
                return ["甲"]
            } delete: { count += 1 }
            XCTFail("Incomplete backup should stop deletion")
        } catch is DictionaryFailure {}
        XCTAssertEqual(count, 0)
        XCTAssertEqual(file?.exists, false)
        do {
            try await recent.removing(["1"], kind: .characters) { files in
                file = files
                try Data([1]).write(to: files.database)
                return ["甲"]
            } delete: { () async throws -> Void in throw CancellationError() }
            XCTFail("Failed removal must not leave a deletion record")
        } catch is CancellationError {}
        XCTAssertEqual(file?.exists, false)
        XCTAssertTrue(recent.operating.isEmpty)
        XCTAssertTrue(RecentDeletions(url: index).items.isEmpty)
        try await recent.removing([], kind: .words) { _ in
            XCTFail("Ordinary removal should not make an archive")
            return []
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
                return []
            } delete: { XCTFail("Should not delete anything") }
            XCTFail("Unreadable manifest should stop deletion")
        } catch is DecodingError {}
        XCTAssertTrue(files.exists)
    }
}
