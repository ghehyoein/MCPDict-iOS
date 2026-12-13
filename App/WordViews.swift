import SwiftUI

struct LookupModes: View {
    @Binding var mode: SearchMode
    var body: some View {
        Picker(ui("查詢方式"), selection: $mode) {
            ForEach(SearchMode.allCases) { Text(compactUI($0.rawValue)).tag($0) }
        }.pickerStyle(.segmented)
    }
}

struct WordModeButton: View {
    @Binding var words: Bool
    var body: some View {
        Button(ui(words ? "字表" : "詞表")) { words.toggle() }
            .accessibilityIdentifier("wordModeButton")
    }
}

@MainActor final class WordLibrary: ObservableObject {
    static let shared = WordLibrary()
    @Published var installed = [WordTable]()
    @Published var catalog = [WordTable]()
    @Published var progress: Double?
    @Published var status = ""
    @Published var error: String?
    @Published var request = WordQuery()
    @Published var names = Set<String>()
    let selector = LanguageSelectionState(namespace: "wordSearch")
    @Published var revision = UUID()
    private var download: Task<Void, Never>?
    private var refreshing = false

    func reload() async {
        do {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--word-fixture"), installed.isEmpty {
                catalog = try await UITestFixtures.installWords()
            }
            #endif
            installed = try await WordStore.shared.installed()
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    func refresh() async {
        guard !refreshing, progress == nil else { return }
        refreshing = true
        defer { refreshing = false }
        var errors = [String]()
        for source in WordSource.allCases {
            do {
                let items = try await WordFeed.catalog(source)
                guard !items.isEmpty, Set(items.map(\.id)).count == items.count else { throw WordFeed.invalid }
                catalog.removeAll { $0.source == source }
                catalog += items.sorted { $0.name < $1.name }
            } catch {
                if Task.isCancelled { return }
                errors.append(error.localizedDescription)
            }
        }
        if !errors.isEmpty { error = errors.joined(separator: "\n") }
    }

    func cancel() { download?.cancel() }
    func install(_ tables: [WordTable], names: [String: String]) {
        guard progress == nil, !tables.isEmpty else { return }
        progress = 0
        download = Task {
            defer { progress = nil; download = nil }
            var errors = [String]()
            let plan = Dictionary(grouping: tables) { names[$0.id] ?? $0.name }
            let points = plan.keys.sorted()
            let queue = points.enumerated().flatMap { index, point in
                (plan[point] ?? []).map { (index, point, $0) }
            }
            for (index, step) in queue.enumerated() {
                let (pointIndex, name, table) = step
                if Task.isCancelled { break }
                status = "\(pointIndex + 1)/\(points.count)  " + name
                progress = Double(index) / Double(tables.count)
                do {
                    let rows = try await WordFeed.fetch(table) { fraction in
                        await MainActor.run { self.progress = (Double(index) + fraction) / Double(tables.count) }
                    }
                    try Task.checkCancellation()
                    try await WordStore.shared.replace(table, rows: rows)
                    var saved = table
                    saved.count = rows.count
                    var local = installed.filter { $0.id != table.id }
                    local.append(saved)
                    installed = local.sorted { $0.id < $1.id }
                    revision = UUID()
                } catch {
                    if Task.isCancelled { break }
                    errors.append(name + " · " + error.localizedDescription)
                    if error is UpstreamRateLimit { break }
                }
            }
            if !errors.isEmpty { error = errors.joined(separator: "\n") }
        }
    }

    func remove(_ ids: Set<String>) async {
        guard progress == nil else { return }
        do {
            try await WordStore.shared.remove(ids)
            await reload()
            revision = UUID()
        } catch { self.error = error.localizedDescription }
    }
}

private struct DirectoryKey: Equatable {
    let tables: [WordTable]
    let revision: Int

    func build(_ reference: [TablePackage]) async -> WordDirectory {
        guard !tables.isEmpty else { return WordDirectory([], reference: []) }
        return await Task.detached(priority: .userInitiated) { WordDirectory(tables, reference: reference) }.value
    }
}

private struct WordSelector: View {
    @EnvironmentObject private var shared: LanguageSelectionState
    let tables: [TablePackage]
    @Binding var names: Set<String>
    @ObservedObject var selector: LanguageSelectionState
    var download = false
    var finished: () -> Void = {}

    var body: some View {
        LanguageSelectionPanel(tables: tables, names: $names, state: selector,
            entryID: selector.namespace, finished: finished, alwaysExpanded: download)
            .onChange(of: shared.custom.schemes, initial: true) { _, schemes in
                guard selector.custom.schemes != schemes else { return }
                var custom = selector.custom
                custom.schemes = schemes
                if !schemes.contains(where: { $0.name == custom.current }) { custom.current = shared.custom.current }
                selector.custom = custom
            }
    }
}

struct WordDownloads: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var library = WordLibrary.shared
    @StateObject private var selector = LanguageSelectionState(namespace: "wordDownloads")
    @State private var directory = WordDirectory([], reference: [])
    @State private var selected = Set<String>()
    @State private var confirm = false
    @State private var refreshing = false
    private var key: DirectoryKey {
        let online = Set(library.catalog.map(\.id))
        return DirectoryKey(tables: library.catalog + library.installed.filter { !online.contains($0.id) }, revision: model.tableRevision)
    }
    private var summary: String {
        let online = Set(library.catalog.compactMap { directory.pointNames[$0.id] }).count
        let local = Set(library.installed.compactMap { directory.pointNames[$0.id] }).count
        return ui("網上詞表 \(online) 份 · 本地詞表 \(local) 份")
    }
    private var states: [String: TableDownloadState] {
        let local = Dictionary(uniqueKeysWithValues: library.installed.map { ($0.id, $0) })
        return directory.archives.mapValues { archives in
            let saved = archives.compactMap { local[$0.id] }
            if saved.isEmpty { return .missing }
            if saved.count < archives.count || archives.contains(where: { table in
                table.source == .atlas && table.count != local[table.id]?.count
            }) { return .update }
            return .downloaded
        }
    }
    var body: some View {
        let ids = Set(selected.flatMap { directory.archives[$0] ?? [] }.map(\.id))
        let downloads = library.catalog.filter { ids.contains($0.id) }
        List {
            SystemText(summary).font(.caption).accessibilityIdentifier("wordTableCounts")
            if refreshing { ProgressView() }
            WordSelector(tables: directory.packages, names: $selected, selector: selector, download: true)
                .environment(\.tableDownloadStates, states)
        }.appPageStyle()
        .navigationTitle(ui("詞表下載"))
        .toolbar(.hidden, for: .tabBar)
        .toolbar { Button(ui("更新目錄")) { Task { await refresh() } }.disabled(refreshing || library.progress != nil) }
        .safeAreaInset(edge: .bottom) {
            HStack {
                if let progress = library.progress {
                    ProgressView(value: progress) { Text(library.status) }
                    Button(ui("取消")) { library.cancel() }
                } else {
                    Text(ui("已選 ") + String(selected.count))
                    Spacer()
                    Button(ui("詞表下載")) { library.install(downloads, names: directory.pointNames) }.disabled(downloads.isEmpty || refreshing)
                    Button(ui("詞表移除"), role: .destructive) { confirm = true }
                        .disabled(ids.isDisjoint(with: library.installed.map(\.id)) || refreshing)
                }
            }.padding().background(.bar)
        }
        .confirmationDialog(ui("詞表移除"), isPresented: $confirm) {
            Button(ui("刪除"), role: .destructive) { Task { await library.remove(ids) } }
        }
        .alert(ui("提示"), isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button(ui("好")) { library.error = nil }
        } message: { Text(library.error ?? "") }
        .task { await library.reload(); if library.catalog.isEmpty { await refresh() } }
        .task(id: key) {
            let value = await key.build(model.availableTables)
            guard !Task.isCancelled else { return }
            directory = value
            selected.formIntersection(value.byName.keys)
        }
    }
    private func refresh() async {
        refreshing = true
        await library.refresh()
        refreshing = false
    }
}

struct WordSearchScreen: View {
    let map: Bool
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var library = WordLibrary.shared
    @State private var directory = WordDirectory([], reference: [])
    @State private var draft = ""
    @FocusState private var focused: Bool
    @AppStorage("wordSpelling") private var spelling = true
    private var key: DirectoryKey { DirectoryKey(tables: library.installed, revision: model.tableRevision) }
    private var query: WordQuery {
        var value = library.request
        value.pointNames = directory.pointNames
        return value
    }
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField(ui("請輸入詞語、讀音、拼音或解釋"), text: $draft)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused).onSubmit(submit)
                QueryButton(action: submit)
                Menu {
                    Toggle(ui("按語言顯示"), isOn: $library.request.byLanguage)
                    Toggle(ui("顯示拼音"), isOn: $spelling)
                } label: { Image(systemName: "ellipsis.circle") }
            }.padding(.horizontal)
            if directory.packages.isEmpty {
                ContentUnavailableView(ui("尚未下載詞表"), systemImage: "text.book.closed")
            } else {
                WordSelector(tables: directory.packages, names: $library.names, selector: library.selector,
                             finished: submit).padding(.horizontal)
                WordResults(query: query, map: map, directory: directory)
            }
        }
        .navigationTitle(ui("詞表"))
        .task { draft = library.request.text; await library.reload() }
        .task(id: key) {
            if library.progress != nil { try? await Task.sleep(for: .milliseconds(600)) }
            guard !Task.isCancelled else { return }
            let value = await key.build(model.availableTables)
            guard !Task.isCancelled else { return }
            if library.request.tables == nil && !value.packages.isEmpty {
                let saved = LanguageSelectionCache().load(library.selector.key)
                library.names = (saved ?? Set(value.byName.keys)).intersection(value.byName.keys)
                library.request.tables = library.names
            } else {
                library.names.formIntersection(value.byName.keys)
            }
            directory = value
        }
        .onChange(of: library.request.text) { _, value in draft = value }
    }
    private func submit() {
        focused = false
        var value = library.request
        value.text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        value.tables = library.names
        library.request = value
    }
}

private struct WordResults: View {
    let query: WordQuery
    let map: Bool
    let directory: WordDirectory
    @EnvironmentObject private var customPalette: CustomPalette
    @AppStorage("colorScheme") private var palette = "atlas"
    @ObservedObject private var library = WordLibrary.shared
    @State private var matches = WordMatches()
    @State private var loading = false
    @State private var failure: String?
    @State private var selected: TablePackage?
    @State private var fit = 0
    @AppStorage("wordSpelling") private var spelling = true
    @AppStorage("baseMapStyle") private var style = "standard"
    @AppStorage(AppTypography.mapKey) private var size = 16.0
    private struct Request: Equatable { let query: WordQuery; let revision: UUID }
    var body: some View {
        VStack {
            if let failure { Text(failure) }
            else if loading { ProgressView() }
            else if matches.total == 0 { Text(ui("沒有結果")); Spacer() }
            else if map {
                NativeDialectMap(points: points, fit: fit, fontSize: size, mapStyle: style) { id in
                    selected = directory.byName[id]
                }
            } else {
                List {
                    ForEach(matches.entries) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                if query.byLanguage { badge(item) }
                                else { Text(item.head).bold().textSelection(.enabled) }
                                Spacer()
                                NavigationLink {
                                    WordResults(query: forHead(item.head), map: true, directory: directory).navigationTitle(item.head)
                                } label: { Image(systemName: "map") }.accessibilityLabel(ui("查看地圖"))
                            }
                            if query.byLanguage { Text(item.head).textSelection(.enabled) }
                            else { badge(item) }
                            if !item.ipa.isEmpty { SystemText(item.ipa) }
                            if spelling && !item.spelling.isEmpty { SystemText(item.spelling, color: .secondaryLabel) }
                            if !item.note.isEmpty { SystemText(item.note) }
                        }.accessibilityElement(children: .contain).listRowSeparator(.hidden)
                    }
                    if matches.entries.count < matches.total {
                        Button(ui("載入更多（每次 100 筆）")) {
                            Task { await load(more: true) }
                        }.disabled(loadingMore)
                    }
                }.listStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Request(query: query, revision: library.revision)) {
            if library.progress != nil { try? await Task.sleep(for: .milliseconds(600)) }
            if !Task.isCancelled { await load(more: false) }
        }
        .sheet(item: $selected) { table in
            NavigationStack {
                WordResults(query: forPoint(table), map: false, directory: directory).navigationTitle(table.name)
                    .toolbar { Button(ui("完成")) { selected = nil } }
            }
        }
    }
    @State private var loadingMore = false
    @State private var generation = 0
    private func load(more: Bool) async {
        generation += 1
        let token = generation
        failure = nil
        loading = !more
        loadingMore = more
        defer { if token == generation { loading = false; loadingMore = false } }
        do {
            let result = try await WordStore.shared.search(query, offset: more ? matches.entries.count : 0, limit: map ? 0 : 100)
            guard token == generation, !Task.isCancelled else { return }
            if more { matches.entries += result.entries } else { matches = result; fit += 1 }
        } catch { if token == generation && !Task.isCancelled { failure = error.localizedDescription } }
    }
    private func forHead(_ head: String) -> WordQuery {
        var value = query
        value.exact = head
        return value
    }
    private func badge(_ entry: WordEntry) -> some View {
        LanguageBadge(name: entry.tableID, table: directory.byName[entry.tableID])
    }
    private func forPoint(_ point: TablePackage) -> WordQuery {
        var value = query
        value.tables = [point.name]
        return value
    }
    private var points: [DialectPoint] {
        directory.packages.compactMap { table in
            guard let count = matches.counts[table.name],
                  var point = DialectPoint.make(table, grouping: palette == "dictionary" ? .dictionary : .atlas,
                                                reading: String(count)) else { return nil }
            if let color = customPalette.colors[table.name] { point.color = color }
            return point
        }
    }
}
