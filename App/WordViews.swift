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
    @Published var atlasRetry: Date?
    @Published var atlasPoint = ""
    @Published var completed = 0
    @Published var removing = false
    @Published var refreshing = false
    var busy: Bool { progress != nil || refreshing || removing }
    private var preparedFixture = false
    @Published var error: String?
    @Published var request = WordQuery()
    @Published var names = Set<String>()
    let selector = LanguageSelectionState(namespace: "wordSearch")
    @Published var revision = UUID()
    private var download: Task<Void, Never>?

    func reload() async {
        do {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--word-fixture"), !preparedFixture {
                catalog = try await UITestFixtures.installWords().filter { WordSource.enabled.contains($0.source) }
                preparedFixture = true
            }
            #endif
            installed = try await WordStore.shared.installed()
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    static func missingSources(in catalog: [WordTable]) -> [WordSource] {
        let available = Set(catalog.map(\.source))
        return WordSource.enabled.filter { !available.contains($0) }
    }

    func refresh(missingOnly: Bool = false) async {
        let sources = missingOnly ? Self.missingSources(in: catalog) : WordSource.enabled
        guard !busy, !sources.isEmpty else { return }
        refreshing = true
        defer { refreshing = false; atlasRetry = nil }
        var errors = [String]()
        for source in sources {
            do {
                let items = try await WordFeed.catalog(source) { until in
                    await MainActor.run { self.atlasRetry = until }
                }
                guard !items.isEmpty, Set(items.map(\.id)).count == items.count else { throw WordFeed.invalid }
                installed = try await WordStore.shared.refreshProfiles(items)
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
        let tables = tables.filter { WordSource.enabled.contains($0.source) }
        guard !busy, !tables.isEmpty else { return }
        completed = 0
        progress = 0
        download = Task {
            defer { progress = nil; download = nil; atlasRetry = nil; atlasPoint = "" }
            var errors = [String]()
            let plan = Dictionary(grouping: tables) { names[$0.id] ?? $0.name }
            var remaining = plan.mapValues(\.count)
            var unavailable = Set<WordSource>()
            for (index, table) in AtlasDownload.ordered(tables).enumerated() {
                if Task.isCancelled { break }
                if unavailable.contains(table.source) { continue }
                let name = names[table.id] ?? table.name
                atlasPoint = table.source == .atlas ? name : ""
                progress = Double(index) / Double(tables.count)
                do {
                    let rows = try await WordFeed.fetch(table, waiting: { until in
                        await MainActor.run { self.atlasRetry = until }
                    }) { fraction in
                        await MainActor.run { self.progress = (Double(index) + fraction) / Double(tables.count) }
                    }
                    try Task.checkCancellation()
                    try await WordStore.shared.replace(table, rows: rows)
                    var saved = table
                    saved.count = rows.count
                    var local = installed.filter { $0.id != table.id }
                    local.append(saved)
                    installed = local.sorted { $0.id < $1.id }
                    remaining[name, default: 0] -= 1
                    if remaining[name] == 0 { completed += 1 }
                    revision = UUID()
                } catch {
                    if Task.isCancelled { break }
                    errors.append(name + " · " + error.localizedDescription)
                    if error is UpstreamRateLimit || error is AtlasClient.RateLimit {
                        unavailable.insert(table.source)
                    }
                }
            }
            if !errors.isEmpty { error = errors.joined(separator: "\n") }
        }
    }

    func remove(_ ids: Set<String>) async {
        guard !busy, !ids.isEmpty else { return }
        removing = true
        defer { removing = false }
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
    let directory: WordDirectory
    @State private var inspected: TablePackage?
    @Binding var names: Set<String>
    @ObservedObject var selector: LanguageSelectionState
    var download = false
    var finished: () -> Void = {}

    var body: some View {
        LanguageSelectionPanel(tables: directory.packages, names: $names, state: selector,
            entryID: selector.namespace, inspect: { inspected = $0 }, finished: finished, alwaysExpanded: download)
            .sheet(item: $inspected) { WordDetail(table: $0, directory: directory) }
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

    private var key: DirectoryKey {
        let online = Set(library.catalog.map(\.id))
        return DirectoryKey(tables: library.catalog + library.installed.filter { !online.contains($0.id) }, revision: model.tableRevision)
    }
    private var summary: String {
        let online = Set(library.catalog.compactMap { directory.pointNames[$0.id] }).count
        let local = Set(library.installed.compactMap { directory.pointNames[$0.id] }).count
        return ui("網上詞表 \(online) 份 · 本地詞表 \(local) 份")
    }
    private var withdrawn: [TablePackage] {
        let verified = Set(library.catalog.map(\.source))
        let online = Set(library.catalog.map(\.id))
        return directory.packages.filter { point in
            guard let sources = directory.archives[point.name] else { return false }
            return sources.allSatisfy { verified.contains($0.source) && !online.contains($0.id) }
        }
    }
    var body: some View {
        let saved = Dictionary(uniqueKeysWithValues: library.installed.map { ($0.id, $0) })
        let updates = library.catalog.filter { $0.needsDownload(over: saved[$0.id]) }
        let pending = Set(updates.map(\.id))
        let states = directory.archives.mapValues { items -> TableDownloadState in
            guard items.contains(where: { saved[$0.id] != nil }) else { return .missing }
            return items.contains(where: { pending.contains($0.id) }) ? .update : .downloaded
        }
        let ids = Set(selected.flatMap { directory.archives[$0] ?? [] }.map(\.id))
        let downloads = updates.filter { ids.contains($0.id) }
        let retired = withdrawn
        List {
            SystemText(summary).font(.caption).accessibilityIdentifier("wordTableCounts")
            WordSelector(directory: directory, names: $selected, selector: selector, download: true)
                .environment(\.tableDownloadStates, states)
            NavigationLink {
                WithdrawnWords(directory: directory, tables: retired)
            } label: {
                HStack {
                    Text(ui("已撤詞表"))
                    Spacer()
                    Text("\(retired.count)").foregroundStyle(.secondary)
                }
            }.accessibilityIdentifier("withdrawnWords")
        }.appPageStyle()
        .navigationTitle(ui("詞表下載")).navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .toolbar { Button(ui("更新目錄")) { Task { await library.refresh() } }.disabled(library.busy) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let retry = library.atlasRetry {
                    HStack {
                        Text(ui("方音圖鑑限流，稍後自動重試"))
                        Text(retry, style: .timer).monospacedDigit().fixedSize()
                    }.font(.caption).padding(6).frame(maxWidth: .infinity).background(.bar)
                } else if !library.atlasPoint.isEmpty {
                    Text(library.atlasPoint).font(.caption).padding(4).frame(maxWidth: .infinity).background(.bar)
                }
                DownloadActions(words: true, selected: selected.count, local: ids.intersection(saved.keys),
                            canDownload: !downloads.isEmpty, updating: library.busy, downloading: library.progress != nil,
                            removing: library.removing, status: "正在取得詞表目錄…", completed: library.completed,
                            progress: library.progress ?? 0, cancel: library.cancel,
                            install: { library.install(downloads, names: directory.pointNames) },
                            remove: { ids in Task { await library.remove(ids) } })
            }
        }
        .alert(ui("提示"), isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button(ui("好")) { library.error = nil }
        } message: { Text(library.error ?? "") }
        .task {
            await library.reload()
            guard !Task.isCancelled else { return }
            await library.refresh(missingOnly: true)
        }
        .task(id: key) {
            let value = await key.build(model.availableTables)
            guard !Task.isCancelled else { return }
            directory = value
            selected.formIntersection(value.byName.keys)
        }
    }
}

private struct WithdrawnWords: View {
    let directory: WordDirectory
    let tables: [TablePackage]
    @ObservedObject private var library = WordLibrary.shared
    @State private var inspected: TablePackage?
    @State private var pending: TablePackage?

    var body: some View {
        let saved = Set(library.installed.map(\.id))
        let visible = tables.filter { point in
            directory.archives[point.name]?.contains { saved.contains($0.id) } == true
        }
        List {
            Section {
                if visible.isEmpty { SystemText(ui("沒有已撤詞表")).foregroundStyle(.secondary) }
                ForEach(visible) { table in
                    Button { inspected = table } label: {
                        LanguageBadge(name: table.name, table: table)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(ui("詞表移除"), role: .destructive) { pending = table }.tint(.red).disabled(library.busy)
                    }
                }
            } footer: { Text(ui("以下詞表不在目前目錄中，可能已撤下或改名。已下載資料仍保留；向左滑動可手動移除。")) }
        }.appPageStyle().navigationTitle(ui("已撤詞表")).navigationBarTitleDisplayMode(.inline)
            .sheet(item: $inspected) { WordDetail(table: $0, directory: directory) }
            .confirmationDialog(ui("是否確定移除所選詞表？"),
                                isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                                titleVisibility: .visible, presenting: pending) { table in
                Button(ui("詞表移除"), role: .destructive) {
                    let ids = Set((directory.archives[table.name] ?? []).map(\.id))
                    Task { await library.remove(ids) }
                }.disabled(library.busy)
                Button(ui("取消"), role: .cancel) {}
            } message: { Text($0.name) }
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
                WordSelector(directory: directory, names: $library.names, selector: library.selector,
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

struct WordResults: View {
    let query: WordQuery
    let map: Bool
    let directory: WordDirectory
    @EnvironmentObject private var customPalette: CustomPalette
    @AppStorage("colorScheme") private var palette = "atlas"
    @ObservedObject private var library = WordLibrary.shared
    @State private var matches = WordMatches()
    @State private var loading = false
    @State private var failure: String?
    @State private var mapHead: String?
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
                                Button { mapHead = item.head } label: { Image(systemName: "map") }
                                    .buttonStyle(.borderless).accessibilityLabel(ui("查看地圖"))
                            }
                            if query.byLanguage { Text(item.head).textSelection(.enabled) }
                            else { badge(item) }
                            if !item.ipa.isEmpty { SystemText(item.ipa, voice: IPARequest(item.ipa)) }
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
        .sheet(item: $selected) { WordDetail(table: $0, directory: directory) }
        .navigationDestination(item: $mapHead) { head in
            WordResults(query: forHead(head), map: true, directory: directory).navigationTitle(head)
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
        Button { selected = directory.byName[entry.tableID] } label: {
            LanguageBadge(name: entry.tableID, table: directory.byName[entry.tableID])
        }.buttonStyle(.plain).accessibilityIdentifier("wordPoint-" + entry.tableID)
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
