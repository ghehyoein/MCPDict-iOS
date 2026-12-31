import XCTest
@testable import MCPDictIOS

final class WithdrawnWordStoreTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var local: URL { root.appendingPathComponent("wordlists.sqlite") }
    private var backup: URL { root.appendingPathComponent("已撤 #1?.sqlite") }
    private let first = WordTable(source: .mcp, name: "甲", location: nil, area: "西南",
        file: "https://example.invalid/old.tsv", metadata: ["詞表來源": "舊版"], gitBlob: "original")
    private let second = WordTable(source: .mcp, name: "乙", location: nil, area: "")
    private let other = WordTable(source: .mcp, name: "丙", location: nil, area: "")
    private let hidden = WordTable(source: .atlas, name: "甲", location: nil, area: "")
    private let words = [["風", "fuŋ", "第一行\n第二行", "feng"], ["月", "yɛ", "", ""], ["月", "yɛ", "", ""]]

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func archive() -> DeletedTableFiles {
        DeletedTableFiles(directory: root.appendingPathComponent(UUID().uuidString))
    }

    func testIndividualArchivesRestoreDespiteSiblingConflictAndDiscardIndependently() async throws {
        let store = WordStore(url: local)
        try await store.replace(first, rows: words)
        try await store.replace(second, rows: [["日", "jit", "", ""]])
        let a = archive(), b = archive()
        let names = try await store.backupWithdrawn(individually: [first.id: a, second.id: b])
        XCTAssertEqual(names, [first.id: first.name, second.id: second.name])
        try await store.remove(Set(names.keys))
        try await store.replace(second, rows: [["新", "s", "", ""]])
        let reopened = WordStore(url: local)
        do {
            try await reopened.restoreWithdrawn(from: b.database)
            XCTFail("A newer copy must not be overwritten")
        } catch is DictionaryFailure {}
        b.discard()
        XCTAssertFalse(b.exists)
        XCTAssertTrue(a.exists)
        try await reopened.restoreWithdrawn(from: a.database)
        let restored = try await reopened.search(WordQuery(tables: [first.name], sourceOrder: true))
        XCTAssertEqual(restored.entries.map { [$0.head, $0.ipa, $0.note, $0.spelling] }, words)
        let newer = try await reopened.search(WordQuery(tables: [second.name]))
        XCTAssertEqual(newer.entries.map(\.head), ["新"])
    }

    func testSplitLegacyArchiveUsesOnlyArchivedRowsAndPreservesOriginal() async throws {
        let store = WordStore(url: local)
        try await store.replace(first, rows: words)
        try await store.replace(second, rows: [["日", "jit", "", ""]])
        let old = archive(), parts = [archive(), archive()]
        let ids: Set<String> = [first.id, second.id]
        let originalNames = try await store.backupWithdrawn(ids, to: old.database)
        let original = try Data(contentsOf: old.database)
        try await store.remove(ids)
        try await store.replace(second, rows: [["新", "s", "", ""]])
        let names = try await store.splitWithdrawn(old, into: parts)
        XCTAssertEqual(names, originalNames)
        XCTAssertEqual(try Data(contentsOf: old.database), original)
        old.discard()
        let recovered = WordStore(url: root.appendingPathComponent("recovered.sqlite"))
        for (name, part) in zip(names, parts) {
            try await recovered.restoreWithdrawn(from: part.database)
            let installed = try await recovered.installed()
            XCTAssertEqual(installed.map(\.name), [name])
            let entries = try await recovered.search(WordQuery(sourceOrder: true))
            XCTAssertEqual(entries.entries.map(\.head), name == first.name ? ["風", "月", "月"] : ["日"])
            try await recovered.remove(ids)
        }
    }

    func testSplitRejectsIncompleteArchiveWithoutPublishingParts() async throws {
        let store = WordStore(url: local)
        try await store.replace(first, rows: words)
        try await store.replace(second, rows: words)
        let old = archive(), parts = [archive(), archive()]
        _ = try await store.backupWithdrawn([first.id, second.id], to: old.database)
        let db = try SQLiteConnection(url: old.database, readOnly: false)
        _ = try db.rows("DELETE FROM words WHERE source=?", [first.id])
        do {
            _ = try await store.splitWithdrawn(old, into: parts)
            XCTFail("A missing table must not cause a partial migration")
        } catch is DictionaryFailure {}
        XCTAssertTrue(old.exists)
        XCTAssertFalse(parts.contains(where: \.exists))
    }

    func testBackupAndRestoreBatchKeepsOnlySelectedVisibleTablesAndOriginalOrder() async throws {
        let all = WordStore(url: local)
        try await all.replace(first, rows: words)
        try await all.replace(second, rows: [["日", "jit", "", ""]])
        try await all.replace(hidden, rows: [["隱", "x", "", ""]])
        try await all.replace(other, rows: [["留", "l", "", ""]])
        let store = WordStore(url: local, visibleSources: [.mcp])
        let ids: Set<String> = [first.id, second.id, hidden.id]
        let before = try await store.installed()
        let names = try await store.backupWithdrawn(ids, to: backup)
        XCTAssertEqual(names, [first.name, second.name].sorted())
        let snapshot = try SQLiteConnection(url: backup)
        let savedIDs = try snapshot.rows("SELECT id FROM sources").compactMap { $0["id"] }
        XCTAssertEqual(Set(savedIDs), [first.id, second.id])
        let afterBackup = try await store.installed()
        XCTAssertEqual(afterBackup, before)
        try await store.remove(ids)
        let remaining = try await all.installed()
        XCTAssertEqual(Set(remaining.map(\.id)), [hidden.id, other.id])

        let reopened = WordStore(url: local, visibleSources: [.mcp])
        try await reopened.restoreWithdrawn(from: backup)
        let restored = try await reopened.installed()
        XCTAssertEqual(restored, before)
        let matches = try await reopened.search(WordQuery(tables: [first.name], sourceOrder: true))
        XCTAssertEqual(matches.entries.map { [$0.head, $0.ipa, $0.note, $0.spelling] }, words)
        let normalized = try await reopened.search(WordQuery(text: "风"))
        XCTAssertEqual(normalized.entries.map(\.head), ["風"])
        let allRows = try await all.search(WordQuery(sourceOrder: true))
        XCTAssertEqual(Set(allRows.entries.map(\.head)), ["風", "月", "日", "隱", "留"])
    }

    func testConflictRejectsWholeBatchAndBackupCanBeRetried() async throws {
        let store = WordStore(url: local)
        try await store.replace(first, rows: words)
        try await store.replace(second, rows: words)
        let ids: Set<String> = [first.id, second.id]
        _ = try await store.backupWithdrawn(ids, to: backup)
        try await store.remove(ids)
        try await store.replace(first, rows: [["新", "s", "", ""]])
        do {
            try await store.restoreWithdrawn(from: backup)
            XCTFail("Conflicting restore should fail")
        } catch let error as DictionaryFailure {
            XCTAssertEqual(error.message, ui("已有同名資料，請先處理後再還原。"))
        }
        let current = try await store.search(WordQuery())
        XCTAssertEqual(current.entries.map(\.head), ["新"])
        try await store.remove([first.id])
        try await store.restoreWithdrawn(from: backup)
        let recovered = try await store.installed()
        XCTAssertEqual(Set(recovered.map(\.id)), ids)
    }

    func testIncompleteBackupAndCorruptRestoreLeaveLiveDataAlone() async throws {
        let store = WordStore(url: local)
        try await store.replace(first, rows: words)
        do {
            _ = try await store.backupWithdrawn([first.id, second.id], to: backup)
            XCTFail("Missing selected table should fail the batch")
        } catch is DictionaryFailure {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        _ = try await store.backupWithdrawn([first.id], to: backup)
        try await store.remove([first.id])
        try await store.replace(other, rows: [["留", "", "", ""]])
        let damaged = try SQLiteConnection(url: backup, readOnly: false)
        _ = try damaged.rows("DELETE FROM words WHERE rowid = (SELECT min(rowid) FROM words)")
        do {
            try await store.restoreWithdrawn(from: backup)
            XCTFail("Truncated table should not be restored")
        } catch let error as DictionaryFailure {
            XCTAssertEqual(error.message, ui("備份資料不完整，無法還原。"))
        }
        let remaining = try await store.search(WordQuery())
        XCTAssertEqual(remaining.entries.map(\.head), ["留"])
    }

    func testInterruptedRestoreRollsBackProfilesAndRows() async throws {
        let store = WordStore(url: local)
        try await store.replace(first, rows: words)
        _ = try await store.backupWithdrawn([first.id], to: backup)
        try await store.remove([first.id])
        let db = try SQLiteConnection(url: local, readOnly: false)
        _ = try db.rows("""
            CREATE TRIGGER interrupt_restore BEFORE INSERT ON words WHEN NEW.head = '月'
            BEGIN SELECT RAISE(ABORT, 'interrupted'); END
            """)
        do {
            try await store.restoreWithdrawn(from: backup)
            XCTFail("Interrupted import must fail")
        } catch let error as DictionaryFailure {
            XCTAssertEqual(error.message, "interrupted")
        }
        XCTAssertTrue(try db.rows("SELECT id FROM sources").isEmpty)
        XCTAssertTrue(try db.rows("SELECT head FROM words").isEmpty)
        _ = try db.rows("DROP TRIGGER interrupt_restore")
        try await store.restoreWithdrawn(from: backup)
        let recovered = try await store.search(WordQuery())
        XCTAssertEqual(recovered.entries.count, words.count)
    }
}
