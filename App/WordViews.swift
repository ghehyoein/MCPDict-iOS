import SwiftUI

struct LookupModes: View {
    @Binding var mode: SearchMode
    @Binding var words: Bool
    var body: some View {
        Picker(ui("查詢方式"), selection: Binding(get: { words ? "詞表" : mode.rawValue }, set: { value in
            words = value == "詞表"
            if let next = SearchMode(rawValue: value) { mode = next }
        })) {
            ForEach(SearchMode.allCases) { Text(compactUI($0.rawValue)).tag($0.rawValue) }
            Text(ui("詞表")).tag("詞表")
        }.pickerStyle(.segmented)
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
    @Published var revision = UUID()
    private var download: Task<Void, Never>?
    private var refreshing = false

    func reload() async {
        do {
            installed = try await WordStore.shared.installed()
            request.tables.formIntersection(installed.map(\.id))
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
                errors.append(source.title + " · " + error.localizedDescription)
            }
        }
        if !errors.isEmpty { error = errors.joined(separator: "\n") }
    }

    func cancel() { download?.cancel() }
    func install(_ tables: [WordTable]) {
        guard progress == nil, !tables.isEmpty else { return }
        progress = 0
        download = Task {
            defer { progress = nil; download = nil }
            var errors = [String]()
            for (index, table) in tables.enumerated() {
                if Task.isCancelled { break }
                status = "\(index + 1)/\(tables.count)  " + table.label
                progress = Double(index) / Double(tables.count)
                do {
                    let rows = try await WordFeed.fetch(table) { fraction in
                        await MainActor.run { self.progress = (Double(index) + fraction) / Double(tables.count) }
                    }
                    try Task.checkCancellation()
                    try await WordStore.shared.replace(table, rows: rows)
                    var saved = table
                    saved.count = rows.count
                    installed.removeAll { $0.id == table.id }
                    installed.append(saved)
                    installed.sort { $0.id < $1.id }
                    revision = UUID()
                } catch {
                    if Task.isCancelled { break }
                    errors.append(table.label + " · " + error.localizedDescription)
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

struct WordDownloads: View {
    @ObservedObject private var library = WordLibrary.shared
    @State private var selected = Set<String>()
    @State private var filter = ""
    @State private var confirm = false
    @State private var refreshing = false
    private var local: Set<String> { Set(library.installed.map(\.id)) }
    private var tables: [WordTable] {
        let online = Set(library.catalog.map(\.id))
        return (library.catalog + library.installed.filter { !online.contains($0.id) }).filter {
            filter.isEmpty || InterfaceLanguage.matches($0.label + $0.area, filter)
        }
    }
    var body: some View {
        let visible = tables
        let installed = local
        let downloads = library.catalog.filter { selected.contains($0.id) }
        let counts = Dictionary(uniqueKeysWithValues: library.installed.map { ($0.id, $0.count ?? 0) })
        List {
            if refreshing { ProgressView() }
            ForEach(WordSource.allCases, id: \.self) { source in
                let items = visible.filter { $0.source == source }
                Section {
                    ForEach(items) { table in
                        Button { toggle(table.id) } label: {
                            HStack {
                                Image(systemName: selected.contains(table.id) ? "checkmark.square.fill" : "square")
                                VStack(alignment: .leading) {
                                    Text(table.name).foregroundStyle(.primary)
                                    Text(table.area).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let count = counts[table.id] {
                                    Text(ui("已下載") + " (\(count))").font(.caption)
                                }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                } header: {
                    HStack {
                        Text(source.title + " (\(items.count))")
                        Spacer()
                        Button(ui("全選")) { selected.formUnion(items.map(\.id)) }
                        Button(ui("清空")) { selected.subtract(items.map(\.id)) }
                    }
                }
            }
        }
        .navigationTitle(ui("詞表下載"))
        .searchable(text: $filter)
        .toolbar { Button(ui("更新目錄")) { Task { await refresh() } }.disabled(refreshing || library.progress != nil) }
        .safeAreaInset(edge: .bottom) {
            HStack {
                if let progress = library.progress {
                    ProgressView(value: progress) { Text(library.status) }
                    Button(ui("取消")) { library.cancel() }
                } else {
                    Text(ui("已選 ") + String(selected.count))
                    Spacer()
                    Button(ui("詞表下載")) { library.install(downloads) }.disabled(downloads.isEmpty || refreshing)
                    Button(ui("詞表移除"), role: .destructive) { confirm = true }.disabled(selected.isDisjoint(with: installed))
                }
            }.padding().background(.bar)
        }
        .confirmationDialog(ui("詞表移除"), isPresented: $confirm) {
            Button(ui("刪除"), role: .destructive) { Task { await library.remove(selected) } }
        }
        .alert(ui("提示"), isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button(ui("好")) { library.error = nil }
        } message: { Text(library.error ?? "") }
        .task { await library.reload(); if library.catalog.isEmpty { await refresh() } }
    }
    private func toggle(_ id: String) {
        if !selected.insert(id).inserted { selected.remove(id) }
    }
    private func refresh() async {
        refreshing = true
        await library.refresh()
        refreshing = false
    }
}

struct WordSearchScreen<Header: View>: View {
    let map: Bool
    @ViewBuilder let header: () -> Header
    @ObservedObject private var library = WordLibrary.shared
    @State private var draft = ""
    @State private var selecting = false
    @FocusState private var focused: Bool
    @AppStorage("wordSpelling") private var spelling = true
    var body: some View {
        VStack(spacing: 8) {
            header()
            HStack {
                TextField(ui("詞語、讀音或解釋"), text: $draft).textFieldStyle(.roundedBorder)
                    .focused($focused).onSubmit(submit)
                Button(ui("查詢"), action: submit)
                Button(ui("刪除")) { draft = ""; submit() }.foregroundStyle(.red)
            }.padding(.horizontal)
            if library.installed.isEmpty {
                NavigationLink(ui("詞表下載")) { WordDownloads() }
                Spacer()
            } else {
                HStack {
                    Button { selecting = true } label: {
                        let count = library.request.tables.isEmpty ? library.installed.count : library.request.tables.count
                        Text(ui("已選 \(count) 個語言點"))
                        Image(systemName: "chevron.down")
                    }
                    Spacer()
                    NavigationLink { WordDownloads() } label: { Image(systemName: "arrow.down.circle") }
                        .accessibilityLabel(ui("詞表下載"))
                    Menu {
                        Toggle(ui("按語言顯示"), isOn: $library.request.byLanguage)
                        Toggle(ui("顯示拼音"), isOn: $spelling)
                    } label: { Image(systemName: "ellipsis.circle") }
                }.padding(.horizontal)
                WordResults(query: library.request, map: map)
            }
        }
        .navigationTitle(ui(map ? "語言地圖" : "漢字音典"))
        .task { draft = library.request.text; await library.reload() }
        .onChange(of: library.request.text) { _, value in draft = value }
        .sheet(isPresented: $selecting) { WordFilters(tables: library.installed, selection: $library.request.tables) }
    }
    private func submit() {
        focused = false
        library.request.text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct WordFilters: View {
    let tables: [WordTable]
    @Binding var selection: Set<String>
    @Environment(\.dismiss) private var dismiss
    @State private var chosen = Set<String>()
    @State private var filter = ""
    var body: some View {
        NavigationStack {
            List {
                ForEach(WordSource.allCases, id: \.self) { source in
                    Section(source.title) {
                        ForEach(tables.filter { $0.source == source && (filter.isEmpty || InterfaceLanguage.matches($0.name + $0.area, filter)) }) { table in
                            Button {
                                if !chosen.insert(table.id).inserted { chosen.remove(table.id) }
                            } label: {
                                Label(table.name, systemImage: chosen.contains(table.id) ? "checkmark.square.fill" : "square")
                            }
                        }
                    }
                }
            }.searchable(text: $filter)
            .navigationTitle(ui("詞表"))
            .toolbar {
                Button(ui("全選")) { chosen = Set(tables.map(\.id)) }
                Button(ui("清空")) { chosen = [] }
                Button(ui("完成")) { selection = chosen.count == tables.count ? [] : chosen; dismiss() }.disabled(chosen.isEmpty)
            }
            .onAppear { chosen = selection.isEmpty ? Set(tables.map(\.id)) : selection }
        }
    }
}

private struct WordResults: View {
    let query: WordQuery
    let map: Bool
    @ObservedObject private var library = WordLibrary.shared
    @State private var matches = WordMatches()
    @State private var loading = false
    @State private var failure: String?
    @State private var selected: WordTable?
    @State private var fit = 0
    @AppStorage("wordSpelling") private var spelling = true
    @AppStorage("baseMapStyle") private var style = "standard"
    @AppStorage(AppTypography.mapKey) private var size = 16.0
    private struct Request: Equatable { let query: WordQuery; let revision: UUID }
    var body: some View {
        let labels = Dictionary(uniqueKeysWithValues: library.installed.map { ($0.id, $0.label) })
        Group {
            if let failure { Text(failure) }
            else if loading { ProgressView() }
            else if matches.total == 0 { Text(ui("沒有結果")); Spacer() }
            else if map {
                NativeDialectMap(points: points, fit: fit, fontSize: size, mapStyle: style) { id in
                    selected = library.installed.first { $0.id == id }
                }
            } else {
                List {
                    ForEach(matches.entries) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(query.byLanguage ? labels[item.tableID] ?? "" : item.head).bold().textSelection(.enabled)
                                Spacer()
                                NavigationLink {
                                    WordResults(query: forHead(item.head), map: true).navigationTitle(item.head)
                                } label: { Image(systemName: "map") }.accessibilityLabel(ui("查看地圖"))
                            }
                            Text(query.byLanguage ? item.head : labels[item.tableID] ?? "").foregroundStyle(AppAccent.color)
                            if !item.ipa.isEmpty { SystemText(item.ipa) }
                            if spelling && !item.spelling.isEmpty { SystemText(item.spelling, color: .secondaryLabel) }
                            if !item.note.isEmpty { SystemText(item.note) }
                        }.listRowSeparator(.hidden)
                    }
                    if matches.entries.count < matches.total {
                        Button(ui("載入更多（每次 100 筆）")) {
                            Task { await load(more: true) }
                        }.disabled(loadingMore)
                    }
                }.listStyle(.plain)
            }
        }
        .task(id: Request(query: query, revision: library.revision)) { await load(more: false) }
        .sheet(item: $selected) { table in
            NavigationStack {
                WordResults(query: forPoint(table), map: false).navigationTitle(table.label)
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
    private func forPoint(_ point: WordTable) -> WordQuery {
        var value = query
        // Two archives can refer to exactly the same site. Show both sources at that coordinate.
        let colocated = library.installed.filter { $0.location == point.location && matches.counts[$0.id] != nil }
        value.tables = Set(colocated.map(\.id))
        return value
    }
    private var points: [DialectPoint] {
        var seen = Set<TableLocation>()
        let groups = Dictionary(grouping: library.installed.filter { matches.counts[$0.id] != nil }, by: \.location)
        return library.installed.compactMap { table in
            guard let location = table.location, location.valid, matches.counts[table.id] != nil,
                  seen.insert(location).inserted else { return nil }
            let count = (groups[location] ?? []).reduce(0) { $0 + (matches.counts[$1.id] ?? 0) }
            return DialectPoint(id: table.id, name: table.name, longitude: location.longitude, latitude: location.latitude,
                                color: table.source == .atlas ? "#8C548C" : "#167D80", reading: String(count))
        }
    }
}
