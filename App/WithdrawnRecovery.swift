import Foundation

struct DeletedTableBatch: Codable {
    enum Kind: String, Codable { case characters, words }
    let kind: Kind
    let names: [String]
}

struct DeletedTableFiles {
    let directory: URL
    var database: URL { directory.appendingPathComponent("rows.sqlite") }
    private var metadata: URL { directory.appendingPathComponent("tables.json") }
    static var invalid: DictionaryFailure { DictionaryFailure(message: ui("備份資料不完整，無法還原。")) }
    var exists: Bool { FileManager.default.fileExists(atPath: database.path) }

    static func prepare(_ destinations: [Self]) async throws {
        for file in destinations {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: file.directory, withIntermediateDirectories: true)
        }
    }

    func saveTables(_ tables: [TablePackage]) async throws {
        try JSONEncoder().encode(tables).write(to: metadata, options: .atomic)
    }
    func loadTables() async throws -> [TablePackage] {
        guard let tables = try? JSONDecoder().decode([TablePackage].self, from: Data(contentsOf: metadata)),
              !tables.isEmpty else { throw Self.invalid }
        return tables
    }
    func discard() { try? FileManager.default.removeItem(at: directory) }
}

extension WordLibrary {
    func restoreWithdrawn(_ item: DeletedCollection, store: RecentDeletions) async throws {
        guard !busy else { return }
        removing = true
        defer { removing = false }
        try await store.restoring(item, kind: .words) { files in
            try await WordStore.shared.restoreWithdrawn(from: files.database)
        }
        await reload()
        revision = UUID()
    }
}
