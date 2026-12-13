import SwiftUI

enum TableGrouping: String, CaseIterable, Identifiable {
    case name = "語言點", atlas = "地圖集二分區", dictionary = "音典分區", administrative = "行政區劃", person = "維護人", custom = "自選分區"
    var id: String { rawValue }
    var displayName: String { self == .person ? "錄入人" : rawValue }
    func path(_ table: TablePackage) -> [String] {
        switch self {
        case .atlas: return table.atlas
        case .dictionary: return table.dictionary
        case .administrative:
            let missing: Set<String> = ["", "/", "／", "-", "—", "null"]
            // The display address omits blanks; it cannot identify which component is a county.
            let parts = ["省", "市", "縣"].compactMap { table.metadata?[$0] }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !missing.contains($0.lowercased()) }
            return parts.isEmpty ? ["未標註行政區"] : parts
        case .name, .person, .custom: return []
        }
    }
}

enum TableDownloadState: String { case downloaded = "已下載", missing = "未下載", update = "可更新" }
private struct DownloadStateKey: EnvironmentKey { static let defaultValue = [String: TableDownloadState]() }
extension EnvironmentValues {
    var tableDownloadStates: [String: TableDownloadState] {
        get { self[DownloadStateKey.self] }
        set { self[DownloadStateKey.self] = newValue }
    }
}

struct DataView: View {
    @EnvironmentObject var model: AppModel
    @State private var names = Set<String>()
    @StateObject private var selector = LanguageSelectionState(namespace: "downloads")
    private var selection: Set<String> { Set(available.filter { names.contains($0.name) }.map(\.id)) }
    private var available: [TablePackage] { model.availableTables }
    var body: some View {
        Group {
            List {
                SystemText(ui("網上字表 \(model.catalog?.tables.count ?? 0) 份 · 本地字表 \(model.installed?.tables.count ?? 0) 份")).font(.caption)
                LanguageSelectionPanel(tables: available, names: $names, state: selector, entryID: "downloadLanguageSelection",
                                       inspect: { model.tableDetail = $0 }, alwaysExpanded: true)
                    .environment(\.tableDownloadStates, model.downloadStates)
                NavigationLink { WithdrawnTablesView() } label: {
                    HStack {
                        Text(ui("已撤字表"))
                        Spacer()
                        Text("\(model.withdrawnTables.count)").foregroundStyle(.secondary)
                    }
                }.accessibilityIdentifier("withdrawnTables")
            }.appPageStyle()
            .navigationTitle(ui("字表下載")).navigationBarTitleDisplayMode(.large)
            .toolbar(.hidden, for: .tabBar)
            .toolbar {
                Button(ui("更新目錄")) { Task { await model.loadCatalog() } }.disabled(model.updating) }
            .safeAreaInset(edge: .bottom, spacing: 0) { TableActions(selection: selection) }
        }.task { await model.start(); if model.catalog == nil { await model.loadCatalog() } }
    }
}

struct WithdrawnTablesView: View {
    @EnvironmentObject var model: AppModel
    @State private var pendingRemoval: TablePackage?
    var body: some View {
        List {
            Section {
                if model.withdrawnTables.isEmpty {
                    SystemText(ui("沒有已撤字表")).foregroundStyle(.secondary)
                }
                ForEach(model.withdrawnTables) { table in
                    Button { model.tableDetail = table } label: {
                        LanguageBadge(name: table.name, table: table)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { pendingRemoval = table } label: {
                                Text(ui("字表移除"))
                            }.tint(.red).disabled(model.updating)
                        }
                }
            } footer: {
                Text(ui("以下字表不在目前目錄中，可能已撤下或改名。已下載資料仍保留；向左滑動可手動移除。"))
            }
        }
        .appPageStyle()
        .navigationTitle(ui("已撤字表")).navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(ui("是否確定移除所選字表？"), isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), titleVisibility: .visible, presenting: pendingRemoval) { table in
            Button(ui("字表移除"), role: .destructive) { model.removeTables([table.id]); pendingRemoval = nil }
                .disabled(model.updating)
            Button(ui("取消"), role: .cancel) { pendingRemoval = nil }
        } message: { table in Text(table.name) }
    }
}

struct TableActions: View {
    @EnvironmentObject var model: AppModel
    let selection: Set<String>
    var body: some View {
        let online = model.downloadableIDs(selection)
        let local = selection.intersection(Set(model.installed?.tables.map(\.id) ?? []))
        DownloadActions(words: false, selected: selection.count, local: local,
                        canDownload: !online.isEmpty, updating: model.updating, downloading: model.downloading,
                        removing: model.removing, status: model.status, completed: model.downloadedCount,
                        progress: model.tableProgress, cancel: model.cancelDownload,
                        install: { model.downloadTables(online) }, remove: model.removeTables)
    }
}

struct DownloadActions: View {
    let words: Bool
    let selected: Int
    let local: Set<String>
    let canDownload, updating, downloading, removing: Bool
    let status: String
    let completed: Int
    let progress: Double
    let cancel, install: () -> Void
    let remove: (Set<String>) -> Void
    @State private var pending: Set<String>?
    private var removeTitle: String { ui(words ? "詞表移除" : "字表移除") }
    private var info: String {
        if removing { return ui("正在移除") }
        if downloading { return ui("已下載 \(completed) 份") }
        return ui(updating ? status : "已選 \(selected) 份")
    }

    var body: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            SystemText(info, color: .white).accessibilityIdentifier("downloadCount")
            if updating {
                ProgressView(value: progress).progressViewStyle(.linear).frame(width: 60)
                    .accessibilityLabel(ui(words ? "詞表處理進度" : "字表處理進度")).accessibilityIdentifier("tableProcessingProgress")
            }
            if downloading {
                Button(ui("取消下載"), action: cancel).accessibilityIdentifier("cancelDownload")
            } else {
                Button(ui(words ? "詞表下載" : "字表下載"), action: install)
                    .disabled(updating || !canDownload).accessibilityIdentifier(words ? "downloadWords" : "downloadTables")
            }
            Button(removeTitle, role: .destructive) { pending = local }
                .tint(.red).foregroundStyle(.red).disabled(updating || local.isEmpty)
                .accessibilityIdentifier(words ? "removeWords" : "removeTables")
        }.font(.subheadline).buttonStyle(.bordered).padding(.horizontal, 10).padding(.vertical, 4)
            .background(.ultraThinMaterial).background(Color.black.opacity(0.45))
            .alert(ui(words ? "是否確定移除所選詞表？" : "是否確定移除所選字表？"),
                   isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                   presenting: pending) { ids in
                Button(removeTitle, role: .destructive) { remove(ids) }.disabled(updating)
                Button(ui("取消"), role: .cancel) {}
            }
    }
}

struct LanguageGroupList: View {
    @EnvironmentObject var model: AppModel
    let tables: [TablePackage]
    let grouping: TableGrouping
    let depth: Int
    var title: String = "全部語言"
    let choose: ([String], String) -> Void
    private var groups: [String: [TablePackage]] {
        Dictionary(grouping: tables.filter { grouping.path($0).count > depth }) { grouping.path($0)[depth] }
    }
    var body: some View {
        List {
            Button(ui("選擇本區全部語言") + "（\(tables.count)）") { choose(tables.map(\.name), title) }
                .accessibilityIdentifier("selectWholeRegion")
            ForEach(groups.keys.sorted(), id: \.self) { key in
                let members = groups[key] ?? []
                NavigationLink {
                    LanguageGroupList(tables: members, grouping: grouping, depth: depth + 1, title: key, choose: choose).navigationTitle(ui(key))
                } label: {
                    HStack { GroupColorSwatch(tables: members, grouping: grouping); LabeledContent(ui(key), value: "\(members.count)") }
                }
            }
            ForEach(tables.filter { grouping.path($0).count <= depth }.sorted { $0.name < $1.name }) { table in
                Button { model.tableDetail = table } label: { LanguageBadge(name: table.name, table: table) }
            }
        }.appPageStyle()
    }
}
