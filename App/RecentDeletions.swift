import SwiftUI

struct DeletedCollection: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var title: String
    var notebook: NotebookArchive?
    var schemes: [CustomLanguageSchemes.Scheme]?
    var recordIndex: Int?
    var batch: DeletedTableBatch?

    func restoringSchemes(into original: CustomLanguageSchemes) throws -> CustomLanguageSchemes {
        guard let schemes else { return original }
        if let recordIndex, let backup = schemes.first, let record = backup.records?.first,
           let i = original.schemes.firstIndex(where: { $0.name == backup.name }) {
            var updated = original
            var rows = updated.schemes[i].orderedRecords
            rows.insert(record, at: min(max(0, recordIndex), rows.count))
            updated.setRecords(rows, in: i)
            return updated
        }
        var source = CustomLanguageSchemes()
        source.schemes = schemes
        return try CustomSchemeArchive(source).merging(into: original)
    }
}
final class RecentDeletions: ObservableObject {
    static let shared: RecentDeletions = {
        #if DEBUG
        if let root = UITestFixtures.withdrawnRoot {
            return RecentDeletions(url: root.appendingPathComponent("recent-deletions.json"))
        }
        #endif
        return RecentDeletions()
    }()
    @Published private(set) var items: [DeletedCollection] = []
    private let url: URL
    private var loadFailure: Error?
    @Published private(set) var operating = Set<UUID>()
    private var archiveRoot: URL { url.deletingPathExtension().appendingPathExtension("archives") }
    func files(for id: UUID) -> DeletedTableFiles {
        DeletedTableFiles(directory: archiveRoot.appendingPathComponent(id.uuidString, isDirectory: true))
    }
    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("recent-deletions.json")) {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            do { items = try JSONDecoder().decode([DeletedCollection].self, from: Data(contentsOf: url)) }
            catch { loadFailure = error }
        }
        try? prune()
        // A process exit while staging a backup or after forgetting it can
        // leave an unreferenced directory. Never clean up an unreadable index.
        if loadFailure == nil, let paths = try? FileManager.default.contentsOfDirectory(at: archiveRoot, includingPropertiesForKeys: nil) {
            let retained = Set(items.map(\.id))
            for path in paths {
                if let id = UUID(uuidString: path.lastPathComponent), !retained.contains(id) {
                    try? FileManager.default.removeItem(at: path)
                }
            }
        }
    }
    private func write(_ value: [DeletedCollection]) throws {
        if let loadFailure { throw loadFailure }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
        let retained = Set(value.map(\.id))
        let discarded = items.filter { $0.batch != nil && !retained.contains($0.id) }
        items = value
        for item in discarded { files(for: item.id).discard() }
    }
    private var unexpired: [DeletedCollection] {
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        return items.filter { $0.date > cutoff || operating.contains($0.id) }
    }
    func prune() throws {
        if let loadFailure { throw loadFailure }
        let retained = unexpired
        if retained.count != items.count { try write(retained) }
    }
    func add(_ item: DeletedCollection) throws { try write([item] + unexpired) }
    func remove(_ id: UUID) throws {
        guard !operating.contains(id) else { return }
        try write(items.filter { $0.id != id })
    }

    // Commit all independent archives in one manifest write. No live table
    // is removed until every selected table has a recoverable copy.
    @MainActor func removing<T>(_ ids: Set<String>, kind: DeletedTableBatch.Kind,
                                backup: ([String: DeletedTableFiles]) async throws -> [String: String],
                                delete: () async throws -> T) async throws -> T {
        guard !ids.isEmpty else { return try await delete() }
        if let loadFailure { throw loadFailure }
        let records = Dictionary(uniqueKeysWithValues: ids.map { ($0, UUID()) })
        let destinations = records.mapValues { files(for: $0) }
        let pending = Set(records.values)
        do {
            try await DeletedTableFiles.prepare(Array(destinations.values))
            let names = try await backup(destinations)
            try Task.checkCancellation()
            let date = Date()
            let entries = try records.map { key, id -> DeletedCollection in
                guard let name = names[key], !name.isEmpty, destinations[key]?.exists == true else {
                    throw DeletedTableFiles.invalid
                }
                return DeletedCollection(id: id, date: date, title: kind == .words ? "已撤詞表" : "已撤字表",
                                         batch: DeletedTableBatch(kind: kind, names: [name]))
            }.sorted { ($0.batch?.names.first ?? "") < ($1.batch?.names.first ?? "") }
            operating.formUnion(pending)
            try write(entries + unexpired)
        } catch {
            operating.subtract(pending)
            for file in destinations.values { file.discard() }
            throw error
        }
        defer { operating.subtract(pending) }
        do { return try await delete() }
        catch {
            // The storage layer rolls back the entire operation on failure.
            try? write(items.filter { !pending.contains($0.id) })
            throw error
        }
    }

    // Version 1.1.2 used a single SQLite file for a batch. Preserve its date
    // and position. Keep the original until the replacement index is durable.
    @MainActor func separateBatch(_ item: DeletedCollection) async throws {
        guard let batch = item.batch, batch.names.count > 1, !operating.contains(item.id),
              items.contains(where: { $0.id == item.id }) else { return }
        let source = files(for: item.id)
        guard source.exists else { throw DeletedTableFiles.invalid }
        operating.insert(item.id)
        defer { operating.remove(item.id) }
        let ids = batch.names.map { _ in UUID() }
        let destinations = ids.map { files(for: $0) }
        do {
            try await DeletedTableFiles.prepare(destinations)
            let names: [String]
            switch batch.kind {
            case .characters: names = try await TableStore.splitWithdrawn(source, into: destinations)
            case .words: names = try await WordStore.shared.splitWithdrawn(source, into: destinations)
            }
            try Task.checkCancellation()
            guard names.sorted() == batch.names.sorted(), destinations.allSatisfy(\.exists),
                  let index = items.firstIndex(where: { $0.id == item.id }) else { throw DeletedTableFiles.invalid }
            let entries = zip(ids, names).map { id, name in
                DeletedCollection(id: id, date: item.date, title: item.title,
                                  batch: DeletedTableBatch(kind: batch.kind, names: [name]))
            }
            var updated = items
            updated.replaceSubrange(index...index, with: entries)
            try write(updated)
        } catch {
            for file in destinations { file.discard() }
            throw error
        }
    }

    @MainActor func restoring(_ item: DeletedCollection, kind: DeletedTableBatch.Kind,
                              restore: (DeletedTableFiles) async throws -> Void) async throws {
        let archive = files(for: item.id)
        guard !operating.contains(item.id), archive.exists,
              let current = items.first(where: { $0.id == item.id }),
              current.batch?.kind == kind, current.batch?.names.count == 1 else {
            throw DeletedTableFiles.invalid
        }
        operating.insert(item.id)
        defer { operating.remove(item.id) }
        try await restore(archive)
        try write(items.filter { $0.id != item.id })
    }
    func capture(before: NotebookArchive, after: NotebookArchive) throws {
        let afterBooks = Set(after.books.map(\.id))
        let memberships = Dictionary(uniqueKeysWithValues: after.entries.map { ($0.id, $0.membership) })
        var removed = NotebookArchive(); removed.books = []; removed.entries = []; removed.selected = []
        for entry in before.entries {
            let lost = entry.membership.subtracting(memberships[entry.id] ?? [])
            if !lost.isEmpty { var copy = entry; copy.books = lost; removed.entries.append(copy) }
        }
        let required = removed.entries.reduce(into: Set<UUID>()) { $0.formUnion($1.membership) }
        removed.books = before.books.filter { !afterBooks.contains($0.id) || required.contains($0.id) }
        guard !removed.books.isEmpty || !removed.entries.isEmpty else { return }
        try add(DeletedCollection(title: "生字本", notebook: removed))
    }
}
struct RecentDeletionsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = RecentDeletions.shared
    @ObservedObject private var words = WordLibrary.shared
    @State private var error: String?
    var body: some View {
        List {
            ForEach(store.items) { item in
                if let batch = item.batch, batch.names.count > 1 {
                    ForEach(batch.names.indices, id: \.self) { index in
                        row(item, name: batch.names[index], awaitingSplit: true)
                    }
                } else {
                    row(item, name: item.batch?.names.first)
                }
            }
        }.appPageStyle().navigationTitle(ui("最近刪除"))
            .task {
                do { try store.prune() } catch { self.error = error.localizedDescription; return }
                for item in store.items where (item.batch?.names.count ?? 0) > 1 {
                    if Task.isCancelled { return }
                    await separate(item)
                }
            }
            .alert(ui("最近刪除"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button(ui("好")) {} } message: { Text(error ?? "") }
    }
    private func row(_ item: DeletedCollection, name: String?, awaitingSplit: Bool = false) -> some View {
        let working = store.operating.contains(item.id)
        return VStack(alignment: .leading) {
            Text(ui(item.title))
            Text(item.date, style: .date).foregroundStyle(.secondary)
            if let book = item.notebook {
                Text(book.books.map(\.title).joined(separator: "、"))
                NavigationLink(ui("查看詳情")) {
                    List(book.entries) { entry in ReadingView(reading: entry.reading) }.appPageStyle()
                        .navigationTitle(ui("最近刪除"))
                }
            }
            if let schemes = item.schemes { Text(schemes.map(\.name).joined(separator: "、")) }
            if let name { Text(verbatim: name) }
            HStack {
                if working { ProgressView() }
                if awaitingSplit {
                    if !working {
                        Button { Task { await separate(item) } } label: { Image(systemName: "arrow.clockwise") }
                    }
                } else {
                    let restoreButton = Button(ui("還原")) { Task { await restore(item) } }
                        .disabled(item.batch?.kind == .words ? words.busy : (item.batch != nil && model.updating))
                    let forgetButton = Button(ui("永久刪除"), role: .destructive) {
                        do { try store.remove(item.id) } catch { self.error = error.localizedDescription }
                    }
                    if let name {
                        restoreButton.accessibilityIdentifier("restoreWithdrawn-" + name)
                        Spacer()
                        forgetButton.accessibilityIdentifier("forgetWithdrawn-" + name)
                    } else {
                        restoreButton
                        Spacer()
                        forgetButton
                    }
                }
            }.buttonStyle(.borderless).disabled(working)
        }
    }
    private func separate(_ item: DeletedCollection) async {
        do { try await store.separateBatch(item) }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func restore(_ item: DeletedCollection) async {
        do {
            if let batch = item.batch {
                switch batch.kind {
                case .characters: try await model.restoreWithdrawnTables(item, store: store)
                case .words: try await words.restoreWithdrawn(item, store: store)
                }
                return
            }
            if let notebook = item.notebook { try model.importNotebook(JSONEncoder().encode(notebook)) }
            if item.schemes != nil {
                model.languageSelection.custom = try item.restoringSchemes(into: model.languageSelection.custom)
            }
            try store.remove(item.id)
        } catch { self.error = error.localizedDescription }
    }
}
