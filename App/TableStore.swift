import Foundation
import CryptoKit

struct TablePackage: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let fullName: String
    let atlas: [String]
    let dictionary: [String]
    let administrative: [String]
    let source: String
    let sourceCommit: String
    fileprivate(set) var recordCount: Int
    let size: Int64
    let sha256: String
    let url: URL
    var metadata: [String: String]? = nil
    var location: TableLocation? = nil
    var atlasColor: String? = nil
    var dictionaryColor: String? = nil
    var format: String? = nil
    var gitBlob: String? = nil
    var isUpstream: Bool { format == "upstream-tsv-v1" }
    var localName: String { id + "-" + sha256 + ".db" }
    func validate() throws {
        guard id.range(of: "^[0-9a-f]{24}$", options: .regularExpression) != nil,
              sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil,
              size > 0, size < 1_000_000_000, (isUpstream || recordCount > 0), !name.isEmpty,
              url.scheme == "https", (isUpstream ? (url.host == "raw.githubusercontent.com" && url.path == "/osfans/MCPDict/\(sourceCommit)/tools/tables/output/\(name).tsv" && gitBlob?.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil) : (url.host == "github.com" && url.path.contains("/releases/download/"))) else {
            throw DictionaryFailure(message: "字表資料包格式不相容")
        }
    }
}

struct TableCatalog: Codable {
    let schemaVersion: Int
    let version: String
    let sourceRepository: String
    let sourceCommit: String
    let scope: String
    let tables: [TablePackage]
    func validate() throws {
        guard schemaVersion == 1, sourceRepository == "https://github.com/osfans/MCPDict",
              Set(tables.map(\.id)).count == tables.count,
              Set(tables.map(\.name)).count == tables.count else {
            throw DictionaryFailure(message: "字表目錄格式不相容")
        }
        for table in tables { try table.validate() }
    }
}

struct TableInstallation: Codable {
    let catalogVersion: String
    let tables: [TablePackage]
    let databaseFile: String?
}

actor TableStore {
    static let catalogURL = URL(string: "https://github.com/ghehyoein/MCPDict-iOS/releases/download/tables-latest/catalog.json")!
    private let repository: DictionaryRepository
    private let root: URL
    private var busy = false
    private var compacting = false
    private let bundledRoot: URL?
    private let fetchTable: @Sendable (URL) async throws -> Data
    init(repository: DictionaryRepository, root: URL? = nil, bundledRoot: URL? = Bundle.main.resourceURL?.appendingPathComponent("BundledTables"), fetchTable: @escaping @Sendable (URL) async throws -> Data = { try await UpstreamTables.get($0, limit: 200_000_000) }) {
        self.bundledRoot = bundledRoot
        self.fetchTable = fetchTable
        self.repository = repository
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tables", isDirectory: true)
    }
    func hasPreviousInstallation() -> Bool {
        FileManager.default.fileExists(atPath: index.path)
            || FileManager.default.fileExists(atPath: root.appendingPathComponent("bundled-installed").path)
    }
    private var index: URL { root.appendingPathComponent("index.json") }
    private func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
    func installBundledTablesIfNeeded() async throws {
        guard let bundledRoot, FileManager.default.fileExists(atPath: bundledRoot.appendingPathComponent("catalog.json").path) else { return }
        try prepare()
        if FileManager.default.fileExists(atPath: TableDownloadCheckpoint.marker(in: root).path) {
            _ = try await restore()
        }
        let marker = root.appendingPathComponent("bundled-installed")
        let data = try Data(contentsOf: bundledRoot.appendingPathComponent("catalog.json"))
        let catalog = try JSONDecoder().decode(TableCatalog.self, from: data)
        try catalog.validate()
        let metadataMarker = root.appendingPathComponent("bundled-metadata-installed")
        if FileManager.default.fileExists(atPath: marker.path) {
            let processedBundle = try? String(contentsOf: metadataMarker, encoding: .utf8)
            guard processedBundle != catalog.sourceCommit else { return }
            let previousBundle = processedBundle ?? (try? String(contentsOf: marker, encoding: .utf8))
            let cached = cachedCatalog()
            // A different cached commit may be a newer manual update. SHA values
            // cannot establish its age, so preserve that catalog as authoritative.
            let useBundle = cached == nil || cached?.sourceCommit == previousBundle
            _ = try synchronizeMetadata(useBundle ? catalog : cached!)
            if useBundle {
                try data.write(to: root.appendingPathComponent("catalog.json"), options: .atomic)
            }
            // Track metadata separately: never reinstall removed tables or replace
            // the user's readings just because a new app bundles newer archives.
            try Data(catalog.sourceCommit.utf8).write(to: metadataMarker, options: .atomic)
            return
        }
        let previous = try await restore()
        let selectionFile = bundledRoot.appendingPathComponent("installed-ids.json")
        let bundledIDs = (try? Data(contentsOf: selectionFile)).flatMap { try? JSONDecoder().decode(Set<String>.self, from: $0) }
        let included = catalog.tables.filter { bundledIDs?.contains($0.id) ?? true }
        var merged = Dictionary(uniqueKeysWithValues: included.map { ($0.id, $0) })
        var overrides = [String]()
        for table in previous?.tables ?? [] where merged[table.id]?.sha256 != table.sha256 {
            merged[table.id] = table; overrides.append(table.name)
        }
        let filename = UUID().uuidString + ".db"
        let destination = root.appendingPathComponent(filename)
        try FileManager.default.copyItem(at: bundledRoot.appendingPathComponent("bundled.db"), to: destination)
        do {
            if !overrides.isEmpty, let oldFile = previous?.databaseFile {
                let db = try SQLiteConnection(url: destination, readOnly: false)
                try db.attachReadOnly(root.appendingPathComponent(oldFile), as: "old")
                let names = String(data: try JSONEncoder().encode(overrides), encoding: .utf8)!
                _ = try db.rows("BEGIN")
                _ = try db.rows("DELETE FROM langs WHERE 語言 IN (SELECT value FROM json_each(?))", [names])
                _ = try db.rows("INSERT INTO langs SELECT 字組, 語言, 讀音, 註釋 FROM old.langs WHERE 語言 IN (SELECT value FROM json_each(?))", [names])
                _ = try db.rows("DELETE FROM info WHERE 簡稱 IN (SELECT value FROM json_each(?))", [names])
                _ = try db.rows("INSERT INTO info SELECT 簡稱, 語言 FROM old.info WHERE 簡稱 IN (SELECT value FROM json_each(?))", [names])
                _ = try db.rows("COMMIT")
                _ = try db.rows("DETACH DATABASE old")
            }
            let state = TableInstallation(catalogVersion: catalog.version, tables: Array(merged.values), databaseFile: filename)
            let encoded = try JSONEncoder().encode(state)
            let pointer = index
            try await repository.activate(destination, requireSample: false) { try encoded.write(to: pointer, options: .atomic) }
        } catch { try? FileManager.default.removeItem(at: destination); throw error }
        if !FileManager.default.fileExists(atPath: root.appendingPathComponent("catalog.json").path) { try data.write(to: root.appendingPathComponent("catalog.json"), options: .atomic) }
        try Data(catalog.version.utf8).write(to: marker, options: .atomic)
        try Data(catalog.sourceCommit.utf8).write(to: metadataMarker, options: .atomic)
    }
    private func bundledData(for table: TablePackage) throws -> Data? {
        guard table.isUpstream, let bundledRoot else { return nil }
        let file = bundledRoot.appendingPathComponent(table.id + ".tsv")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file)
        var blob = Data("blob \(data.count)\0".utf8); blob.append(data)
        let hash = Insecure.SHA1.hash(data: blob).map { String(format: "%02x", $0) }.joined()
        return hash == table.gitBlob ? data : nil
    }
    private func recoverDownloadIfNeeded(checkIntegrity: Bool = true) async throws {
        _ = try await TableDownloadCheckpoint.recover(in: root, repository: repository, checkIntegrity: checkIntegrity)
    }
    func restore() async throws -> TableInstallation? {
        try prepare()
        if !busy, FileManager.default.fileExists(atPath: TableDownloadCheckpoint.marker(in: root).path) {
            busy = true
            defer { busy = false }
            try await recoverDownloadIfNeeded()
        }
        guard FileManager.default.fileExists(atPath: index.path) else { return nil }
        let state = try JSONDecoder().decode(TableInstallation.self, from: Data(contentsOf: index))
        for table in state.tables { try table.validate() }
        if let file = state.databaseFile {
            guard file.range(of: "^[0-9A-Fa-f-]{36}\\.db$", options: .regularExpression) != nil else {
                throw DictionaryFailure(message: "本地資料索引錯誤")
            }
            try await repository.open(root.appendingPathComponent(file))
        }
        if !busy { removeCommittedShards(state) }
        return state
    }
    // Build a new immutable database in the background. Normal downloads/removals
    // may proceed; a changed pointer makes this candidate obsolete, never authoritative.
    func optimizeStorageIfNeeded(beforeActivation: @Sendable () async throws -> Void = {}) async throws -> TableInstallation? {
        guard !busy, !compacting, !FileManager.default.fileExists(atPath: TableDownloadCheckpoint.marker(in: root).path) else { return nil }
        compacting = true
        defer { compacting = false }
        try prepare()
        for file in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            where file.lastPathComponent.hasPrefix(".storage-optimization-") && (file.pathExtension == "compact" || file.lastPathComponent.hasSuffix(".compact-journal")) {
            try? FileManager.default.removeItem(at: file)
        }
        guard let original = try? Data(contentsOf: index) else { return nil }
        let state = try JSONDecoder().decode(TableInstallation.self, from: original)
        for table in state.tables { try table.validate() }
        guard let filename = state.databaseFile,
              filename.range(of: "^[0-9A-Fa-f-]{36}\\.db$", options: .regularExpression) != nil else { return nil }
        let source = root.appendingPathComponent(filename)
        guard try SQLiteConnection(url: source).needsStorageOptimization() else { return nil }
        let size = (try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0
        let available = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard available > size * 2 + 30_000_000 else { return nil }
        let candidate = root.appendingPathComponent(".storage-optimization-" + UUID().uuidString + ".compact")
        defer { try? FileManager.default.removeItem(at: candidate) }
        let build = Task.detached(priority: .utility) {
            let db = try SQLiteConnection(url: candidate, readOnly: false)
            db.enableCancellation()
            _ = try db.rows("PRAGMA cache_size=-8192")
            try db.copyRetainedLanguages(from: source)
            try db.compactStoragePages()
            try db.validate(requireSample: false)
        }
        try await withTaskCancellationHandler(operation: { try await build.value }, onCancel: { build.cancel() })
        try await beforeActivation()
        try Task.checkCancellation()
        // Only this short validation/activation phase blocks other mutations.
        guard !busy, try Data(contentsOf: index) == original else { return nil }
        busy = true
        defer { busy = false }
        let destination = root.appendingPathComponent(UUID().uuidString + ".db")
        try FileManager.default.moveItem(at: candidate, to: destination)
        let optimized = TableInstallation(catalogVersion: state.catalogVersion, tables: state.tables, databaseFile: destination.lastPathComponent)
        let encoded = try JSONEncoder().encode(optimized), pointer = index
        do {
            try await repository.activate(destination, requireSample: false, checkIntegrity: false) {
                try encoded.write(to: pointer, options: .atomic)
            }
        } catch { try? FileManager.default.removeItem(at: destination); throw error }
        try? FileManager.default.removeItem(at: source)
        return optimized
    }

    // The active combined database owns these readings after the index commits.
    // Per-table imports are staging files, not a second permanent installation.
    private func removeCommittedShards(_ state: TableInstallation) {
        guard let file = state.databaseFile else { return }
        let committed = Set(state.tables.map(\.localName))
        let shards = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).filter { url in
            let name = url.lastPathComponent
            guard name != file else { return false }
            // UUID databases and .partial files are unpublished staging files.
            // Uncommitted per-table imports remain available for download retry.
            return committed.contains(name) || url.pathExtension == "partial" ||
                name.range(of: "^[0-9A-Fa-f-]{36}\\.db$", options: .regularExpression) != nil
        }
        guard !shards.isEmpty else { return }
        // A damaged legacy primary database must not cause its staging copies to
        // be discarded. This one-time check runs only while duplicates exist.
        do { try SQLiteConnection(url: root.appendingPathComponent(file)).validate(requireSample: false) }
        catch { return }
        for shard in shards { try? FileManager.default.removeItem(at: shard) }
    }
    func catalog() async throws -> TableCatalog {
        try await refreshCatalog().catalog
    }
    // Refresh archive information without replacing, adding or removing installed readings.
    func refreshCatalog(progress: @escaping @Sendable (Double) async -> Void = { _ in },
                        fetch: @escaping @Sendable (URL) async throws -> Data = { try await UpstreamTables.get($0) }) async throws -> (catalog: TableCatalog, installation: TableInstallation?) {
        guard !busy else { throw DictionaryFailure(message: "正在處理字表") }
        busy = true
        defer { busy = false }
        try await recoverDownloadIfNeeded()
        let cached = cachedCatalog()
        let latest = try await UpstreamTables.catalog(cached: cached, progress: { await progress($0 * 0.85) }, fetch: fetch)
        try Task.checkCancellation()
        try prepare()
        let installation = try synchronizeMetadata(latest)
        await progress(0.95)
        if cached?.sourceCommit != latest.sourceCommit {
            try JSONEncoder().encode(latest).write(to: root.appendingPathComponent("catalog.json"), options: .atomic)
        }
        await progress(1)
        return (latest, installation)
    }
    private func synchronizeMetadata(_ catalog: TableCatalog) throws -> TableInstallation? {
        guard FileManager.default.fileExists(atPath: index.path) else { return nil }
        let state = try JSONDecoder().decode(TableInstallation.self, from: Data(contentsOf: index))
        let latest = Dictionary(uniqueKeysWithValues: catalog.tables.map { ($0.id, $0) })
        let tables = state.tables.map { old -> TablePackage in
            guard old.isUpstream, let new = latest[old.id], new.isUpstream, old.name == new.name else { return old }
            // Keep the installed content identity: changed TSVs must still show as updatable.
            return TablePackage(id: old.id, name: old.name, fullName: new.fullName,
                atlas: new.atlas, dictionary: new.dictionary, administrative: new.administrative,
                source: new.source, sourceCommit: old.sourceCommit, recordCount: old.recordCount,
                size: old.size, sha256: old.sha256, url: old.url, metadata: new.metadata,
                location: new.location, atlasColor: new.atlasColor, dictionaryColor: new.dictionaryColor,
                format: old.format, gitBlob: old.gitBlob)
        }
        guard tables != state.tables else { return state }
        let updated = TableInstallation(catalogVersion: state.catalogVersion, tables: tables, databaseFile: state.databaseFile)
        try JSONEncoder().encode(updated).write(to: index, options: .atomic)
        return updated
    }
    func cachedCatalog() -> TableCatalog? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("catalog.json")),
              let cached = try? JSONDecoder().decode(TableCatalog.self, from: data),
              (try? cached.validate()) != nil else { return nil }
        return cached
    }
    private func verify(_ file: URL, table: TablePackage) throws {
        if table.isUpstream {
            let db = try SQLiteConnection(url: file)
            try db.validate(requireSample: false)
            guard try db.rows("SELECT 1 FROM langs WHERE 語言 != ? LIMIT 1", [table.name]).isEmpty,
                  !(try db.rows("SELECT 1 FROM langs LIMIT 1")).isEmpty else { throw DictionaryFailure(message: "字表內容不符") }
            return
        }
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber
        guard size?.int64Value == table.size else { throw DictionaryFailure(message: "\(table.name)：檔案大小不符") }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == table.sha256 else {
            throw DictionaryFailure(message: "\(table.name)：SHA-256 校驗失敗")
        }
        let db = try SQLiteConnection(url: file)
        try db.validate(requireSample: false)
        let counts = try db.rows("SELECT count(*) AS n FROM langs WHERE 語言 = ?", [table.name])
        guard Int(counts.first?["n"] ?? "") == table.recordCount,
              try db.rows("SELECT 1 FROM langs WHERE 語言 != ? LIMIT 1", [table.name]).isEmpty else {
            throw DictionaryFailure(message: "\(table.name)：字表內容不符")
        }
    }
    // Testable local path and network path share validation and the atomic commit.
    func apply(_ catalog: TableCatalog, selected: Set<String>, localFiles: [String: URL] = [:], progress: @Sendable (String) async -> Void) async throws -> TableInstallation {
        guard !busy else { throw DictionaryFailure(message: "正在處理字表") }
        busy = true
        defer { busy = false }
        try await recoverDownloadIfNeeded()
        return try await applyInternal(catalog, selected: selected, localFiles: localFiles, progress: progress)
    }
    private func applyInternal(_ catalog: TableCatalog, selected: Set<String>, localFiles: [String: URL] = [:], verifiedIDs: Set<String> = [], phaseProgress: @Sendable (Double) async -> Void = { _ in }, progress: @Sendable (String) async -> Void) async throws -> TableInstallation {
        try catalog.validate()
        guard selected.isSubset(of: Set(catalog.tables.map(\.id))) else { throw DictionaryFailure(message: "選取項目不在目前目錄中") }
        try prepare()
        await phaseProgress(0.05)
        let tables = catalog.tables.filter { selected.contains($0.id) }.sorted { $0.id < $1.id }
        let previous = try await restore()
        let previousByID = Dictionary(uniqueKeysWithValues: (previous?.tables ?? []).map { ($0.id, $0) })
        let reusable = previous?.databaseFile != nil
        let changed = tables.filter { !reusable || previousByID[$0.id]?.sha256 != $0.sha256 }
        let changedIDs = Set(changed.map(\.id))
        if reusable, changed.isEmpty, selected == Set(previousByID.keys), let previous {
            let state = TableInstallation(catalogVersion: catalog.version, tables: tables, databaseFile: previous.databaseFile)
            try JSONEncoder().encode(state).write(to: index, options: .atomic)
            removeCommittedShards(state)
            return state
        }
        let rebuildRetained: Bool
        if changed.isEmpty {
            // Deletion only. A full removal writes just the index. Smaller
            // removals can clone the active file on APFS, and a bulk removal
            // rebuilds only the survivors. A full-database space estimate
            // rejects all three unnecessarily. Failed writes discard staging.
            let retainedSize = tables.reduce(Int64(0)) { $0 + $1.size }
            let previousSize = (previous?.tables ?? []).reduce(Int64(0)) { $0 + $1.size }
            if !tables.isEmpty, retainedSize < previousSize / 2, let file = previous?.databaseFile {
                rebuildRetained = try SQLiteConnection(url: root.appendingPathComponent(file)).canRebuildStorage()
            } else {
                rebuildRetained = false
            }
        } else {
            rebuildRetained = try previous?.databaseFile.map { try SQLiteConnection(url: root.appendingPathComponent($0)).needsStorageOptimization() } ?? false
            let bytes = changed.reduce(Int64(0)) { $0 + $1.size }
            let available = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
            var previousBytes: Int64 = 0
            if let filename = previous?.databaseFile {
                let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(filename).path)
                previousBytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            }
            guard available > previousBytes + bytes * 12 + 30_000_000 else { throw DictionaryFailure(message: "空間不足，請釋放儲存空間後重試") }
        }
        var created = [URL]()
        var committed = false
        defer { if !committed { for file in created { try? FileManager.default.removeItem(at: file) } } }
        for (offset, table) in changed.enumerated() {
            try Task.checkCancellation()
            await progress("\(offset + 1)/\(tables.count) · \(table.name)")
            let file = root.appendingPathComponent(table.localName)
            if !FileManager.default.fileExists(atPath: file.path) {
                created.append(file)
                if table.isUpstream {
                    let data: Data
                    if let local = localFiles[table.id] { data = try Data(contentsOf: local) }
                    else if let bundled = try bundledData(for: table) { data = bundled }
                    else { data = try await UpstreamTables.get(table.url, limit: 200_000_000) }
                    try UpstreamTables.importTSV(data, table: table, to: file)
                } else if let local = localFiles[table.id] {
                    try FileManager.default.copyItem(at: local, to: file)
                } else {
                    let (temporary, response) = try await URLSession.shared.download(from: table.url)
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw DictionaryFailure(message: "\(table.name)：下載失敗") }
                    try FileManager.default.moveItem(at: temporary, to: file)
                }
            }
            if !verifiedIDs.contains(table.id) { try verify(file, table: table) }
        }
        try Task.checkCancellation()
        await progress("建立已選字表的離線索引…")
        let assembled = tables.isEmpty ? nil : root.appendingPathComponent(UUID().uuidString + ".db")
        if let assembled {
            created.append(assembled)
            if !rebuildRetained, let oldFile = previous?.databaseFile {
                try FileManager.default.copyItem(at: root.appendingPathComponent(oldFile), to: assembled)
            }
            await phaseProgress(0.25)
            let output = try SQLiteConnection(url: assembled, readOnly: false)
            output.enableCancellation()
            // This is an unpublished staging copy; a failed operation discards it.
            _ = try output.rows("PRAGMA journal_mode=MEMORY")
            _ = try output.rows("PRAGMA cache_size=-16384")
            if rebuildRetained, let oldFile = previous?.databaseFile {
                try output.copyRetainedLanguages(from: root.appendingPathComponent(oldFile), names: tables.filter { !changedIDs.contains($0.id) }.map(\.name))
            } else if !reusable {
                let first = try SQLiteConnection(url: root.appendingPathComponent(tables[0].localName))
                for name in ["langs", "info", "mcpdict"] {
                    guard let sql = try first.rows("SELECT sql FROM sqlite_master WHERE name=?", [name]).first?["sql"] else { throw DictionaryFailure(message: "字表結構缺失") }
                    _ = try output.rows(SQLiteConnection.storageSchema(sql, table: name))
                }
            } else {
                let removed = (previous?.tables ?? []).filter { !selected.contains($0.id) || changedIDs.contains($0.id) }.map(\.name)
                try output.transaction { try output.removeLanguages(removed) }
            }
            await phaseProgress(0.75)
            for table in changed {
                try Task.checkCancellation()
                try output.attachReadOnly(root.appendingPathComponent(table.localName), as: "shard")
                try output.transaction {
                    _ = try output.rows("INSERT INTO main.langs SELECT 字組, 語言, 讀音, 註釋 FROM shard.langs ORDER BY rowid")
                    _ = try output.rows("INSERT INTO main.info (簡稱, 語言) SELECT 簡稱, 語言 FROM shard.info")
                }
                _ = try output.rows("DETACH DATABASE shard")
            }
        }
        let state = TableInstallation(catalogVersion: catalog.version, tables: tables, databaseFile: assembled?.lastPathComponent)
        let data = try JSONEncoder().encode(state)
        let pointer = index
        try Task.checkCancellation()
        if let assembled {
            // All imported shards have already passed full integrity/hash checks;
            // existing pages come from our immutable active database. SQLite has
            // committed the edits to this private copy. Recheck its schema and FTS
            // query before switching, without scanning every untouched page again.
            try await repository.activate(assembled, requireSample: false, checkIntegrity: false) { try data.write(to: pointer, options: .atomic) }
        } else {
            try await repository.clear { try data.write(to: pointer, options: .atomic) }
        }
        await phaseProgress(0.95)
        committed = true
        let retained = Set([assembled?.lastPathComponent].compactMap { $0 })
        for file in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "db" && !retained.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
        return state
    }
    private func prefetchSources(_ tables: [TablePackage], localFiles: [String: URL]) async throws -> [String: Data] {
        try await withThrowingTaskGroup(of: (String, Data).self) { group in
            var sources = [String: Data]()
            for table in tables where table.isUpstream {
                try Task.checkCancellation()
                if FileManager.default.fileExists(atPath: root.appendingPathComponent(table.localName).path) { continue }
                if let file = localFiles[table.id] { sources[table.id] = try Data(contentsOf: file) }
                else if let data = try bundledData(for: table) { sources[table.id] = data }
                else {
                    let fetch = fetchTable
                    group.addTask { (table.id, try await fetch(table.url)) }
                }
            }
            for try await (id, data) in group { sources[id] = data }
            return sources
        }
    }
    // Count a table only after its readings and metadata are durably committed.
    // Queries keep using the previous immutable database until stop/completion.
    func download(_ catalog: TableCatalog, selected: Set<String>, localFiles: [String: URL] = [:], completedCount: @escaping @Sendable (Int) async -> Void = { _ in }, progress: @escaping @Sendable (String) async -> Void) async throws -> TableDownloadResult {
        guard !busy else { throw DictionaryFailure(message: "正在處理字表") }
        busy = true
        defer { busy = false }
        try catalog.validate()
        guard selected.isSubset(of: Set(catalog.tables.map(\.id))) else { throw DictionaryFailure(message: "選取項目不在目前目錄中") }
        try prepare()
        try await recoverDownloadIfNeeded()
        let previous = try await restore()
        let retained = Dictionary(uniqueKeysWithValues: (previous?.tables ?? []).map { ($0.id, $0) })
        let requested = catalog.tables.filter {
            selected.contains($0.id) && (previous?.databaseFile == nil || retained[$0.id]?.sha256 != $0.sha256)
        }.sorted { $0.id < $1.id }
        if requested.isEmpty, let previous {
            return TableDownloadResult(installation: previous, cancelled: false, failure: nil, completed: 0)
        }
        let bytes = requested.reduce(Int64(0)) { $0 + $1.size }
        var previousBytes: Int64 = 0
        if let previousFile = previous?.databaseFile {
            let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(previousFile).path)
            previousBytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        }
        let available = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard available > previousBytes + bytes * 12 + 30_000_000 else { throw DictionaryFailure(message: "空間不足，請先釋放儲存空間") }
        var failure: String?
        var completed = 0
        var checkpoint: TableDownloadCheckpoint?
        await completedCount(0)
        do {
            for batch in TableDownloadBatch.make(requested) {
                try Task.checkCancellation()
                let sources = try await prefetchSources(batch, localFiles: localFiles)
                for table in batch {
                    try Task.checkCancellation()
                    await progress("\(completed + 1)/\(requested.count) · \(table.name)")
                    try Task.checkCancellation()
                    let file = root.appendingPathComponent(table.localName)
                    if !FileManager.default.fileExists(atPath: file.path) {
                        let staging = root.appendingPathComponent(UUID().uuidString + ".partial")
                        defer { try? FileManager.default.removeItem(at: staging) }
                        if table.isUpstream {
                            guard let data = sources[table.id] else { throw DictionaryFailure(message: "字表下載資料缺失") }
                            try UpstreamTables.importTSV(data, table: table, to: staging)
                        } else if let local = localFiles[table.id] {
                            try FileManager.default.copyItem(at: local, to: staging)
                        } else {
                            let (temporary, response) = try await URLSession.shared.download(from: table.url)
                            defer { try? FileManager.default.removeItem(at: temporary) }
                            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw DictionaryFailure(message: "\(table.name)：下載失敗") }
                            try FileManager.default.moveItem(at: temporary, to: staging)
                        }
                        if !table.isUpstream { try verify(staging, table: table) }
                        try FileManager.default.moveItem(at: staging, to: file)
                    } else { try verify(file, table: table) }
                    try Task.checkCancellation()
                    if checkpoint == nil { checkpoint = try TableDownloadCheckpoint(root: root, previous: previous, version: catalog.version) }
                    try checkpoint!.merge(table, from: file)
                    try? FileManager.default.removeItem(at: file)
                    completed += 1
                    await completedCount(completed)
                    await progress("已完成 \(completed)/\(requested.count) · \(table.name)")
                }
            }
        } catch {
            if !Task.isCancelled && !(error is CancellationError) { failure = error.localizedDescription }
        }
        checkpoint?.close()
        await progress(Task.isCancelled ? "正在保存已完成的字表…" : "正在建立查詢索引…")
        // Only the small atomic activation is uncancellable, not the SQL imports.
        // On force quit, restore() activates the same per-table checkpoints.
        let checkpointRoot = root, checkpointRepository = repository
        let recovered = try await Task.detached {
            try await TableDownloadCheckpoint.recover(in: checkpointRoot, repository: checkpointRepository, checkIntegrity: false)
        }.value
        let state = recovered ?? previous ?? TableInstallation(catalogVersion: catalog.version, tables: [], databaseFile: nil)
        return TableDownloadResult(installation: state, cancelled: Task.isCancelled, failure: failure, completed: completed)
    }
    func remove(selected: Set<String>, progress: @escaping @Sendable (Double) async -> Void = { _ in }) async throws -> TableInstallation {
        guard !busy else { throw DictionaryFailure(message: "正在處理字表") }
        busy = true
        defer { busy = false }
        try await recoverDownloadIfNeeded()
        let previous = try await restore()
        let remaining = (previous?.tables ?? []).filter { !selected.contains($0.id) }
        let catalog = TableCatalog(schemaVersion: 1, version: previous?.catalogVersion ?? "local", sourceRepository: UpstreamTables.repository, sourceCommit: remaining.first?.sourceCommit ?? "", scope: "", tables: remaining)
        let result = try await applyInternal(catalog, selected: Set(remaining.map(\.id)), phaseProgress: progress) { _ in }
        await progress(1)
        return result
    }

}

extension TableStore {
    // Check the reading and metadata tables before publishing any backup.
    @discardableResult
    private static func validateWithdrawn(_ url: URL, tables: [TablePackage]) throws -> [TablePackage] {
        let db = try SQLiteConnection(url: url)
        db.enableCancellation()
        try db.validate(requireSample: false)
        let names = Set(tables.map(\.name))
        let source = try db.substringSource()
        var counts = [String: Int]()
        if tables.count == 1, let table = tables.first {
            // Independent archives need one scan and no grouping or sorting.
            let row = try db.rows("SELECT count(*) AS n, count(CASE WHEN 語言=? THEN 1 END) AS matching FROM \(source)", [table.name]).first
            if let row, row["n"] == row["matching"] { counts[table.name] = Int(row["n"] ?? "") }
        } else {
            for row in try db.rows("SELECT 語言, count(*) AS n FROM \(source) GROUP BY 語言") {
                guard let name = row["語言"], counts[name] == nil else { throw DeletedTableFiles.invalid }
                counts[name] = Int(row["n"] ?? "")
            }
        }
        let metadata = try db.rows("SELECT 簡稱 FROM info").compactMap { $0["簡稱"] }
        guard counts.count == tables.count, Set(metadata) == names else {
            throw DictionaryFailure(message: "字表內容不符")
        }
        // Online catalogs report zero for an unknown count. Save the measured
        // count in the backup so later partial loss cannot pass as a full restore.
        var checked = tables
        for index in checked.indices {
            let table = checked[index]
            guard let count = counts[table.name], count > 0,
                  table.recordCount == 0 || table.recordCount == count else { throw DeletedTableFiles.invalid }
            checked[index].recordCount = count
        }
        return checked
    }

    // Open the installation once and keep the same snapshot for all selections.
    private func withWithdrawnSource<T>(_ ids: Set<String>,
                                        backup: (URL, [TablePackage], Bool) async throws -> T) async throws -> T {
        guard !busy else { throw DictionaryFailure(message: "正在處理字表") }
        busy = true
        defer { busy = false }
        try await recoverDownloadIfNeeded()
        guard !ids.isEmpty, let state = try await restore(), let file = state.databaseFile else {
            throw DictionaryFailure(message: "本地資料索引錯誤")
        }
        let tables = state.tables.filter { ids.contains($0.id) }
        guard tables.count == ids.count, Set(tables.map(\.id)) == ids else {
            throw DictionaryFailure(message: "選取項目不在目前目錄中")
        }
        return try await backup(root.appendingPathComponent(file), tables, tables.count == state.tables.count)
    }

    func backupWithdrawn(individually destinations: [String: DeletedTableFiles]) async throws -> [String: String] {
        try await withWithdrawnSource(Set(destinations.keys)) { source, tables, entireDatabase in
            for table in tables {
                guard let files = destinations[table.id] else { throw DeletedTableFiles.invalid }
                try await Self.writeIndividual(table, from: source, to: files, entireDatabase: entireDatabase && tables.count == 1)
            }
            return Dictionary(uniqueKeysWithValues: tables.map { ($0.id, $0.name) })
        }
    }

    // A 1.1.2 archive may hold several tables. Keep its contents unchanged
    // until every replacement has been verified and the new index committed.
    static func splitWithdrawn(_ source: DeletedTableFiles, into destinations: [DeletedTableFiles]) async throws -> [String] {
        let tables = try await source.loadTables().sorted { $0.name < $1.name }
        guard tables.count == destinations.count, Set(tables.map(\.id)).count == tables.count,
              Set(tables.map(\.name)).count == tables.count else { throw DeletedTableFiles.invalid }
        for table in tables { try table.validate() }
        try validateWithdrawn(source.database, tables: tables)
        for (table, files) in zip(tables, destinations) {
            try await writeIndividual(table, from: source.database, to: files, entireDatabase: tables.count == 1)
        }
        return tables.map(\.name)
    }

    private static func writeIndividual(_ table: TablePackage, from source: URL, to files: DeletedTableFiles,
                                        entireDatabase: Bool) async throws {
        let checked = try writeWithdrawn([table], from: source, to: files.database, entireDatabase: entireDatabase)
        try await files.saveTables(checked)
    }

    func backupWithdrawn(_ ids: Set<String>, to url: URL) async throws -> [TablePackage] {
        try await withWithdrawnSource(ids) { source, tables, entireDatabase in
            try Self.writeWithdrawn(tables, from: source, to: url, entireDatabase: entireDatabase)
        }
    }

    private static func writeWithdrawn(_ tables: [TablePackage], from source: URL, to url: URL,
                                       entireDatabase: Bool) throws -> [TablePackage] {
        try Task.checkCancellation()
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(UUID().uuidString + ".partial")
        defer { try? FileManager.default.removeItem(at: staging) }
        if entireDatabase {
            // Also preserves legacy reference tables when the installation is emptied.
            try FileManager.default.copyItem(at: source, to: staging)
        }
        do {
            let db = try SQLiteConnection(url: staging, readOnly: false)
            db.enableCancellation()
            if !entireDatabase { try db.copyRetainedLanguages(from: source, names: tables.map(\.name)) }
            // Some legacy installs have readings and a valid local package but
            // no corresponding info row. Repair the archive only. The readings
            // must still exist and pass validation before removal is allowed.
            let existing = Set(try db.rows("SELECT 簡稱 FROM info").compactMap { $0["簡稱"] })
            let missing = tables.filter { !existing.contains($0.name) }
            if !missing.isEmpty {
                try db.transaction {
                    try db.batch("INSERT INTO info(簡稱, 語言) VALUES(?, ?)") { insert in
                        for table in missing { try insert([table.name, table.fullName]) }
                    }
                }
            }
        }
        let checked = try validateWithdrawn(staging, tables: tables)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: staging, to: url)
        return checked
    }

    private func appendWithdrawn(_ archive: URL, to destination: URL) throws {
        let db = try SQLiteConnection(url: destination, readOnly: false)
        db.enableCancellation()
        try db.attachReadOnly(archive, as: "deleted")
        try db.transaction {
            // Retain the active database's independent reference data. Use
            // shared column names so legacy metadata survives reordered fields.
            // Let SQLite assign fresh IDs, as later downloads can reuse old ones.
            for table in ["langs", "info"] {
                let existing = Set(try db.rows("PRAGMA main.table_info(\(table))").compactMap { $0["name"] })
                let columns = try db.rows("PRAGMA deleted.table_info(\(table))").compactMap { $0["name"] }
                    .filter { existing.contains($0) }
                    .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                    .joined(separator: ",")
                _ = try db.rows("INSERT INTO main.\(table) (\(columns)) SELECT \(columns) FROM deleted.\(table) ORDER BY rowid")
            }
        }
    }

    func restoreWithdrawn(_ tables: [TablePackage], from url: URL) async throws -> TableInstallation {
        guard !busy else { throw DictionaryFailure(message: "正在處理字表") }
        busy = true
        defer { busy = false }
        try await recoverDownloadIfNeeded()
        let previous = try await restore()
        guard !tables.isEmpty, previous?.databaseFile != nil || (previous?.tables.isEmpty ?? true) else {
            throw DictionaryFailure(message: "本地資料索引錯誤")
        }
        let combined = (previous?.tables ?? []) + tables
        guard Set(combined.map(\.id)).count == combined.count, Set(combined.map(\.name)).count == combined.count else {
            throw DictionaryFailure(message: ui("已有同名資料，請先處理後再還原。"))
        }
        for table in tables { try table.validate() }
        do {
            try Self.validateWithdrawn(url, tables: tables)
        } catch {
            try Task.checkCancellation()
            throw DictionaryFailure(message: ui("備份資料不完整，無法還原。"))
        }
        let old = previous?.databaseFile.map { root.appendingPathComponent($0) }
        let destination = root.appendingPathComponent(UUID().uuidString + ".db")
        let state = TableInstallation(catalogVersion: previous?.catalogVersion ?? "local",
                                      tables: combined.sorted { $0.id < $1.id }, databaseFile: destination.lastPathComponent)
        let data = try JSONEncoder().encode(state), pointer = index
        do {
            try Task.checkCancellation()
            try FileManager.default.copyItem(at: old ?? url, to: destination)
            if old != nil { try appendWithdrawn(url, to: destination) }
            try Task.checkCancellation()
            try await repository.activate(destination, requireSample: false, checkIntegrity: false) {
                try data.write(to: pointer, options: .atomic)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        if let old { try? FileManager.default.removeItem(at: old) }
        return state
    }
}

struct TableDownloadResult {
    let installation: TableInstallation
    let cancelled: Bool
    let failure: String?
    let completed: Int
}
