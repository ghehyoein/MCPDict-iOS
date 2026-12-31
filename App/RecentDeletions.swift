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

    // The small manifest must be durable before the original tables are
    // removed. Large SQLite payloads live outside both the JSON and caches.
    @MainActor func removing<T>(_ ids: Set<String>, kind: DeletedTableBatch.Kind,
                                backup: (DeletedTableFiles) async throws -> [String],
                                delete: () async throws -> T) async throws -> T {
        guard !ids.isEmpty else { return try await delete() }
        if let loadFailure { throw loadFailure }
        let id = UUID()
        let archive = files(for: id)
        operating.insert(id)
        defer { operating.remove(id) }
        do {
            try FileManager.default.createDirectory(at: archive.directory, withIntermediateDirectories: true)
            let names = try await backup(archive)
            guard names.count == ids.count, archive.exists else { throw DeletedTableFiles.invalid }
            try Task.checkCancellation()
            try add(DeletedCollection(id: id, title: kind == .words ? "已撤詞表" : "已撤字表",
                                      batch: DeletedTableBatch(kind: kind, names: names.sorted())))
        } catch {
            archive.discard()
            throw error
        }
        do { return try await delete() }
        catch {
            // Both removal APIs use transactional updates. A rejected delete
            // keeps the original and needs no second copy in Recently Deleted.
            try? write(items.filter { $0.id != id })
            throw error
        }
    }

    @MainActor func restoring(_ item: DeletedCollection, kind: DeletedTableBatch.Kind,
                              restore: (DeletedTableFiles) async throws -> Void) async throws {
        let archive = files(for: item.id)
        guard !operating.contains(item.id), items.contains(where: { $0.id == item.id && $0.batch?.kind == kind }),
              archive.exists else { throw DeletedTableFiles.invalid }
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
                VStack(alignment: .leading) {
                    Text(ui(item.title)); Text(item.date, style: .date).foregroundStyle(.secondary)
                    if let book = item.notebook {
                        Text(book.books.map(\.title).joined(separator: "、"))
                        NavigationLink(ui("查看詳情")) {
                            List(book.entries) { entry in ReadingView(reading: entry.reading) }.appPageStyle()
                                .navigationTitle(ui("最近刪除"))
                        }
                    }
                    if let schemes = item.schemes { Text(schemes.map(\.name).joined(separator: "、")) }
                    if let batch = item.batch {
                        Text(verbatim: batch.names.joined(separator: "、"))
                    }
                    let working = store.operating.contains(item.id)
                    HStack {
                        if working { ProgressView() }
                        Button(ui("還原")) { Task { await restore(item) } }
                            .disabled(item.batch?.kind == .words ? words.busy : (item.batch != nil && model.updating))
                        Spacer()
                        Button(ui("永久刪除"), role: .destructive) { do { try store.remove(item.id) } catch { self.error = error.localizedDescription } }
                    }.buttonStyle(.borderless).disabled(working)
                }
            }
        }.appPageStyle().navigationTitle(ui("最近刪除"))
            .onAppear { do { try store.prune() } catch { self.error = error.localizedDescription } }
            .alert(ui("最近刪除"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button(ui("好")) {} } message: { Text(error ?? "") }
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
