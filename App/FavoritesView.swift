import SwiftUI
import UniformTypeIdentifiers

enum NotebookCategory: String, CaseIterable {
    case language = "語言", pronunciation = "發音", character = "單字", hidden = "隱藏"
    func keys(_ reading: Reading) -> [String] {
        switch self {
        case .language: return [reading.language]
        case .pronunciation: return [reading.pronunciation]
        case .character: return CharacterResults.characters(reading.characters)
        case .hidden: return []
        }
    }
}

// Each classification is an independent view of the same saved IDs.
struct NotebookGroup: Identifiable {
    let id: String
    let title: String
    let entries: [SavedReading]
    static func make(_ entries: [SavedReading], categories: Set<NotebookCategory>) -> [Self] {
        if categories.isEmpty || categories == [.hidden] { return [Self(id: "all", title: "", entries: entries)] }
        return NotebookCategory.allCases.filter(categories.contains).flatMap { category in
            var groups = [String: [SavedReading]]()
            for item in entries {
                for key in category.keys(item.reading) { groups[key, default: []].append(item) }
            }
            return groups.keys.sorted().map { key in
                Self(id: category.rawValue + "\u{0}" + key, title: ui(category.rawValue) + " · " + key, entries: groups[key]!)
            }
        }
    }
}

// Calculate the visible slice and its menu once per update, outside the row builders.
struct NotebookFilter {
    let keys: [String]
    let currentKey: String
    let shown: [SavedReading]
    let tablesByReading: [String: String]

    init(entries: [SavedReading], category: NotebookCategory, selectedKey: String) {
        guard category != .hidden else {
            keys = []; currentKey = ""; shown = entries; tablesByReading = [:]
            return
        }
        var unique = Set<String>(), tables = [String: String]()
        for entry in entries {
            let reading = entry.reading
            for key in category.keys(reading) {
                if unique.insert(key).inserted && category == .pronunciation { tables[key] = reading.language }
            }
        }
        let ordered = unique.sorted()
        let selected = unique.contains(selectedKey) ? selectedKey : (ordered.first ?? "")
        keys = ordered
        currentKey = selected
        tablesByReading = tables
        shown = entries.filter { category.keys($0.reading).contains(selected) }
    }
}

struct FavoritesView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject private var customPalette: CustomPalette
    @AppStorage("colorScheme") private var palette = "atlas"
    @AppStorage("notebookCategory") private var stored = ""
    @State private var selectedKey = ""
    @State private var selection = Set<UUID>()
    @State private var selecting = false
    @State private var showBooks = false
    @State private var map: ToolMapResult?
    @State private var exporting = false
    @State private var importing = false
    @State private var transferMessage: String?
    private var category: NotebookCategory { NotebookCategory(rawValue: stored) ?? .hidden }
    @ViewBuilder private func choiceBar(_ filter: NotebookFilter) -> some View {
        if !filter.keys.isEmpty {
            let keys = filter.keys, currentKey = filter.currentKey, tablesByReading = filter.tablesByReading
            ScrollView(.horizontal) {
                LazyHStack {
                    ForEach(keys, id: \.self) { key in
                        Button { selectedKey = key } label: { Text(key) }
                            .buttonStyle(.bordered).tint(key == currentKey ? AppAccent.color : (category == .language ? .white : .gray))
                            .background {
                                if category == .language && key != currentKey {
                                    let colors = TableColors.displayHexes(model.table(named: key), palette == "dictionary" ? .dictionary : .atlas,
                                                                          overrideColor: customPalette.colors[key])
                                    TableColors.gradient(colors).clipShape(.buttonBorder)
                                }
                            }
                        if category == .pronunciation {
                            IPAPlayButton(request: IPARequest(key, table: tablesByReading[key].flatMap { model.table(named: $0) }))
                        }
                    }
                }
            }.accessibilityIdentifier("notebookChoiceBar")
        }
    }
    var body: some View {
        let entries = model.visibleFavorites
        let filter = NotebookFilter(entries: entries, category: category, selectedKey: selectedKey)
        let shown = filter.shown
        let groups = [NotebookGroup(id: "current", title: "", entries: shown)]
        NavigationStack {
            List {
                Section { NavigationLink(ui("自選分區")) { CustomSchemeManager(state: model.languageSelection) } }
                Section {
                    Button { showBooks = true } label: {
                        HStack {
                            Text(ui("生字本")); Spacer()
                            Text(model.notebook.books.filter { model.notebook.selected.contains($0.id) }.map(\.title).joined(separator: "、"))
                                .lineLimit(1).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                        }
                    }.accessibilityIdentifier("chooseNotebooks")
                    Picker(ui("生字本分類"), selection: $stored) {
                        ForEach(NotebookCategory.allCases, id: \.self) { Text(compactUI($0.rawValue)).tag($0.rawValue) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("notebookCategory")
                    choiceBar(filter)

                }
                if model.notebook.books.isEmpty { SystemText(ui("請先新建生字本。")) }
                else if model.notebook.selected.isEmpty { SystemText(ui("請選擇要查看的生字本。")) }
                else if entries.isEmpty { SystemText(ui("點擊查詢結果旁的星號，即可加入所選生字本。")) }
                ForEach(groups) { group in
                    Section {
                        ForEach(group.entries) { saved in
                            HStack(alignment: .top) {
                                if selecting {
                                    Button {
                                        if !selection.insert(saved.id).inserted { selection.remove(saved.id) }
                                    } label: {
                                        Image(systemName: selection.contains(saved.id) ? "checkmark.square.fill" : "square").contentTransition(.identity).transaction { $0.animation = nil; $0.disablesAnimations = true }.padding(8)
                                    }.buttonStyle(.borderless).accessibilityLabel(ui("選擇") + saved.reading.characters)
                                }
                                VStack(alignment: .leading) {
                                    ReadingView(reading: saved.reading, showsPlayback: true)
                                    if !selecting {
                                        Button(ui("在字典中查詢")) {
                                            model.mode = .character
                                            model.query = saved.reading.characters
                                            model.dictionaryWords = false
                                            model.activeTab = 0
                                            QueryHistory.record(model.query, mode: .character, namespace: "dictionary")
                                            Task { await model.search() }
                                        }.buttonStyle(.borderless)
                                    }
                                    TextField(ui("個人筆記"), text: Binding(get: { saved.note }, set: { note in
                                        model.setNote(note, for: saved.id)
                                    }), axis: .vertical)
                                }
                            }
                            .overlay {
                                if selecting {
                                    Button { if !selection.insert(saved.id).inserted { selection.remove(saved.id) } } label: {
                                        Color.clear.contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityLabel(ui("選擇") + saved.reading.characters)
                                        .accessibilityIdentifier("selectNotebookRow-" + saved.reading.characters)
                                }
                            }
                        }.onDelete { indices in remove(Set(indices.map { group.entries[$0].id })) }
                    } header: { if !group.title.isEmpty { Text(verbatim: group.title).textCase(nil) } }
                }
            }.appPageStyle()
            .safeAreaInset(edge: .bottom) {
                if selecting {
                        HStack {
                            Button(ui("全選")) { selection = Set(shown.map(\.id)) }
                            Spacer()
                            SystemText(ui("已選 ") + String(selection.count))
                            Menu(ui("加入生字本")) {
                                ForEach(model.notebook.books) { book in Button(book.title) { model.addFavorites(selection, to: book.id) } }
                            }.disabled(selection.isEmpty)
                            Button(ui("刪除"), role: .destructive) { remove(selection) }.disabled(selection.isEmpty)
                        }.buttonStyle(.borderless)
                        .padding(12).appPanelBackground(radius: 14)
                        .padding(.horizontal).padding(.bottom, 6).accessibilityIdentifier("notebookSelectionActions")
                }
            }
            .exportShareSheet(isPresented: $exporting, filename: "漢字音典生字本.txt", data: {
                try ExportFiles.json(model.notebook.exportingSelected())
            }, onError: { model.error = $0.localizedDescription })
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText]) { result in
                do {
                    let url = try result.get()
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    try model.importNotebook(Data(contentsOf: url))
                    transferMessage = ui("已合併匯入生字本，原有內容已保留。")
                } catch { model.error = error.localizedDescription }
            }
            .alert(ui("生字本匯入"), isPresented: Binding(get: { transferMessage != nil }, set: { if !$0 { transferMessage = nil } })) {
                Button(ui("好")) { transferMessage = nil }
            } message: { Text(transferMessage ?? "") }
            .onAppear {
                if stored.isEmpty {
                    let old = UserDefaults.standard.string(forKey: "notebookCategories") ?? ""
                    stored = old.split(separator: "|").compactMap { NotebookCategory(rawValue: String($0)) }.first?.rawValue ?? NotebookCategory.hidden.rawValue
                }
            }
            .onChange(of: stored) { _, _ in selectedKey = ""; selection = [] }
            .onChange(of: selectedKey) { _, _ in selection.formIntersection(Set(shown.map(\.id))) }
            .sheet(item: $map) { ToolsComparisonMap(points: $0.points, title: "生字本") }
            .sheet(isPresented: $showBooks) { BookPicker() }
             .onChange(of: model.notebook.selected) { _, _ in selection = [] }
             .navigationTitle(ui("生字本")).toolbar {
                Button {
                    let points = CollectionMap.readings(shown, tables: model.availableTables, grouping: palette == "dictionary" ? .dictionary : .atlas, colors: customPalette.colors)
                    if points.isEmpty { model.error = ui("當前結果沒有可用的地圖座標。") }
                    else { map = ToolMapResult(points: points) }
                } label: { Image(systemName: "map") }.accessibilityLabel(ui("在地圖上顯示")).accessibilityIdentifier("notebookMap")
                Menu {
                    Button(ui("匯出所選生字本")) { exporting = true }.disabled(model.notebook.selected.isEmpty)
                    Button(ui("匯入生字本")) { importing = true }
                } label: { Image(systemName: "square.and.arrow.up.on.square") }.accessibilityLabel(ui("匯入及匯出"))
                Button(ui(selecting ? "完成" : "編輯")) { selecting.toggle(); selection = [] }
            }
        }
    }
    private func remove(_ ids: Set<UUID>) {
        model.removeVisibleFavorites(ids)
        selection.formIntersection(Set(model.visibleFavorites.map(\.id)))
    }
}
