import SwiftUI
import UniformTypeIdentifiers

struct CustomSchemeArchive: Codable {
    var format = "MCPDict-custom-languages"
    var version = 1
    var schemes: [CustomLanguageSchemes.Scheme]
    init(_ source: CustomLanguageSchemes) {
        var source = source; source.retainColors(); schemes = source.schemes
    }
    func merging(into source: CustomLanguageSchemes) throws -> CustomLanguageSchemes {
        guard format == "MCPDict-custom-languages", version == 1, !schemes.isEmpty else {
            throw DictionaryFailure(message: ui("無效的自選分區檔案"))
        }
        var result = source; result.retainColors()
        var indices = Dictionary(uniqueKeysWithValues: result.schemes.enumerated().map { ($0.element.name, $0.offset) })
        for scheme in schemes {
            let name = CustomLanguageSchemes.normalize(scheme.name)
            guard !name.isEmpty, !name.components(separatedBy: "－").contains(""), let hex = scheme.colorHex.flatMap(CustomLanguageSchemes.validColor) else {
                throw DictionaryFailure(message: ui("無效的自選分區檔案"))
            }
            guard (scheme.records ?? []).allSatisfy({ record in
                scheme.languages.contains(record.language) && record.position >= 0 &&
                (record.color == nil || CustomLanguageSchemes.validColor(record.color!) != nil)
            }) else { throw AndroidSchemeWorkbook.invalid }
            guard (scheme.languageColors ?? [:]).values.allSatisfy({ CustomLanguageSchemes.validColor($0) != nil }) else {
                throw AndroidSchemeWorkbook.invalid
            }
            if let index = indices[name] {
                for (language, color) in scheme.languageColors ?? [:] where !result.schemes[index].languages.contains(language) {
                    if result.schemes[index].languageColors == nil { result.schemes[index].languageColors = [:] }
                    result.schemes[index].languageColors?[language] = color
                }
                let existing = result.schemes[index].languages
                let additions = (scheme.records ?? []).filter { !existing.contains($0.language) }
                if !additions.isEmpty { result.schemes[index].records = (result.schemes[index].records ?? []) + additions }
                result.schemes[index].languages.formUnion(scheme.languages)
            } else {
                indices[name] = result.schemes.count
                result.schemes.append(.init(name: name, languages: scheme.languages, colorHex: hex, languageColors: scheme.languageColors, records: scheme.records, inheritsColor: scheme.inheritsColor))
            }
        }
        return result
    }
}

struct CustomSchemeDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var archive: CustomSchemeArchive
    init(_ source: CustomLanguageSchemes) { archive = CustomSchemeArchive(source) }
    init(configuration: ReadConfiguration) throws {
        archive = try JSONDecoder().decode(CustomSchemeArchive.self, from: configuration.file.regularFileContents ?? Data())
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return FileWrapper(regularFileWithContents: try encoder.encode(archive))
    }
}

struct CustomSchemeManager: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var state: LanguageSelectionState
    @State private var renaming: String?
    @State private var naming = false
    @State private var name = ""
    @State private var importing = false
    @State private var exporting = false
    @State private var exportRoot: String?
    @State private var exchange: SchemeExchangeSelection?
    @State private var incoming: CustomSchemeArchive?
    @State private var importName = ""
    @State private var confirmImport = false
    @State private var replaceImport = false
    @State private var isWorkbook = false
    @State private var message: String?
    @State private var map: ToolMapResult?
    @State private var selecting = false
    @State private var selection = Set<String>()
    private var exported: CustomLanguageSchemes {
        var value = state.custom; value.retainColors()
        if selecting { value.schemes.removeAll { !CustomLanguageSchemes.belongs($0.name, to: selection) } }
        return value
    }
    var body: some View {
        List {
            ForEach(state.custom.schemes) { scheme in
                HStack {
                    if selecting {
                        Button { if !selection.insert(scheme.name).inserted { selection.remove(scheme.name) } } label: {
                            Image(systemName: selection.contains(scheme.name) ? "checkmark.square.fill" : "square").padding(8)
                        }.buttonStyle(.borderless).accessibilityIdentifier("selectScheme-" + scheme.name)
                    }
                if selecting {
                    Button { if !selection.insert(scheme.name).inserted { selection.remove(scheme.name) } } label: {
                        HStack {
                        Circle().fill(TableColors.color(state.custom.schemes.firstIndex(where: { $0.name == scheme.name }).map { state.custom.color(at: $0) } ?? "#808080")).frame(width: 16, height: 16)
                        Text(scheme.name == "默認方案" ? ui("默認方案") : scheme.name).foregroundStyle(Color.primary)
                        Spacer(); Text("\(scheme.languages.count)").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                    }.buttonStyle(.borderless).accessibilityIdentifier("selectSchemeRow-" + scheme.name)
                } else {
                    NavigationLink { CustomSchemeEditor(state: state, originalName: scheme.name) } label: {
                        HStack {
                        Circle().fill(TableColors.color(state.custom.schemes.firstIndex(where: { $0.name == scheme.name }).map { state.custom.color(at: $0) } ?? "#808080")).frame(width: 16, height: 16)
                        Text(scheme.name == "默認方案" ? ui("默認方案") : scheme.name).foregroundStyle(Color.primary)
                        Spacer(); Text("\(scheme.languages.count)").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                    }.accessibilityIdentifier("schemeEditor-" + scheme.name)
                }
                    if selecting {
                        Button(ui("改名")) { renaming = scheme.name; name = scheme.name; naming = true }.buttonStyle(.borderless)
                    }
                }
                .contextMenu {
                    SchemeMoveMenu(state: state, name: scheme.name) { message = $0 }
                    Button(ui("複製")) { state.custom.duplicateBranches([scheme.name], suffix: ui("副本")) }
                }
                .swipeActions(edge: .trailing) {
                    Button(ui("刪除"), role: .destructive) { remove([scheme.name]) }
                        .tint(.red)
                        .disabled(state.custom.branchNames([scheme.name]).count == state.custom.schemes.count)
                }
            }.onMove { source, destination in
                state.custom.retainColors()
                state.custom.schemes.move(fromOffsets: source, toOffset: destination)
            }

        }.appPageStyle().environment(\.editMode, .constant(selecting ? .active : .inactive))
            .navigationTitle(ui("自選分區")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(ui("新建")) { renaming = nil; name = ""; naming = true }
                    Button { showMap(selecting ? selection : Set(state.custom.schemes.map(\.name))) } label: { Image(systemName: "map") }
                        .accessibilityLabel(ui("在地圖上顯示")).accessibilityIdentifier("customSchemesMap")
                    Menu {
                        Menu(ui("匯出自選分區")) {
                            Menu(ui("純文字") + " (.txt)") {
                                Button(ui(selecting ? "已選" : "全部方案")) { beginExport(root: nil, workbook: false) }
                                ForEach(exported.schemes) { scheme in
                                    Button(scheme.name) { beginExport(root: scheme.name, workbook: false) }
                                }
                            }
                            Menu("Excel (.xlsx)") {
                                Button(ui("全部語言模板")) { beginExchange(nil) }
                                ForEach(exported.schemes) { scheme in
                                    Button(scheme.name) { beginExchange(scheme.name) }
                                }
                            }
                            Menu(ui("完整備份") + " (.xlsx)") {
                                ForEach(exported.schemes) { scheme in
                                    Button(scheme.name) { beginExport(root: scheme.name, workbook: true) }
                                }
                            }
                        }.disabled(selecting && selection.isEmpty)
                        Button(ui("匯入自選分區")) { importing = true }
                    } label: { Image(systemName: "square.and.arrow.up.on.square") }.accessibilityLabel(ui("匯入及匯出"))
                    Button(ui(selecting ? "完成" : "編輯")) { selecting.toggle(); selection = [] }
                }
            }
            .sheet(item: $map) { ToolsComparisonMap(points: $0.points, title: "自選分區") }
            .sheet(item: $exchange) { SchemeExchangeView(selection: $0) }
            .safeAreaInset(edge: .bottom) {
                if selecting {
                    HStack {
                        Button(ui("全選")) { selection = Set(state.custom.schemes.map(\.name)) }
                        Spacer(); Text(ui("已選 ") + String(selection.count))
                        Button(ui("複製")) { state.custom.duplicateBranches(selection, suffix: ui("副本")) }.disabled(selection.isEmpty)
                        Button(ui("刪除"), role: .destructive) { remove(selection) }
                            .disabled(selection.isEmpty || state.custom.branchNames(selection).count == state.custom.schemes.count)
                    }.buttonStyle(.borderless).padding(12)
                        .appPanelBackground(radius: 14)
                        .padding(.horizontal).padding(.bottom, 6)
                }
            }
            .alert(ui(renaming == nil ? "新建" : "改名"), isPresented: $naming) {
                TextField(ui("方案名稱（空格可分級，如：江淮 洪巢）"), text: $name)
                Button(ui("取消"), role: .cancel) {}
                Button(ui("保存")) {
                    if let old = renaming {
                        if !state.custom.rename(name, scheme: old) { message = ui("方案名稱不能為空或重複") }
                        selection = []
                    } else if !state.custom.create(name) { message = ui("方案名稱不能為空或重複") }
                }
            }
            .exportShareSheet(isPresented: $exporting, filename: (exportRoot ?? (isWorkbook ? ui("全部語言模板") : "MCPDict-custom-languages")) + (isWorkbook ? ".xlsx" : ".txt"), data: {
                var source = exported
                if isWorkbook, let exportRoot { return try AndroidSchemeWorkbook.write(source, root: exportRoot) }
                if let exportRoot {
                    source.schemes.removeAll { !CustomLanguageSchemes.belongs($0.name, to: [exportRoot]) }
                }
                return try ExportFiles.json(CustomSchemeArchive(source))
            }, onError: { model.error = $0.localizedDescription })
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, UTType(filenameExtension: "xlsx") ?? .spreadsheet]) { result in
                Task { @MainActor in
                    do {
                        let url = try result.get()
                        let catalog = model.availableTables
                        let archive = try await Task.detached {
                            let access = url.startAccessingSecurityScopedResource()
                            defer { if access { url.stopAccessingSecurityScopedResource() } }
                            if url.pathExtension.lowercased() == "xlsx" { return try AndroidSchemeWorkbook.read(url, tables: catalog) }
                            return try JSONDecoder().decode(CustomSchemeArchive.self, from: Data(contentsOf: url))
                        }.value
                        if url.pathExtension.lowercased() == "xlsx", let root = archive.schemes.first {
                            incoming = archive; importName = root.name; confirmImport = true; return
                        }
                        state.custom = try archive.merging(into: state.custom)
                        message = ui("已合併匯入自選分區，原有內容及配色已保留。")
                    } catch { model.error = error.localizedDescription }
                }
            }
            .alert(ui("匯入自選分區"), isPresented: $confirmImport) {
                TextField(ui("方案"), text: $importName)
                Button(ui("取消"), role: .cancel) { incoming = nil }
                Button(ui("保存")) {
                    let name = CustomLanguageSchemes.normalize(importName)
                    if !state.custom.branchNames([name]).isEmpty { replaceImport = true }
                    else { applyWorkbook() }
                }
            }
            .alert(ui("取代同名方案？"), isPresented: $replaceImport) {
                Button(ui("取消"), role: .cancel) { incoming = nil }
                Button(ui("取代"), role: .destructive) { applyWorkbook() }
            }
            .alert(ui("自選分區"), isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button(ui("好")) { message = nil }
            } message: { Text(message ?? "") }
    }
    private func applyWorkbook() {
        defer { incoming = nil }
        guard var archive = incoming, let root = archive.schemes.first?.name else { return }
        let name = CustomLanguageSchemes.normalize(importName)
        guard !name.isEmpty, !name.components(separatedBy: "－").contains("") else { message = ui("方案名稱不能為空或重複"); return }
        for i in archive.schemes.indices { archive.schemes[i].name = name + String(archive.schemes[i].name.dropFirst(root.count)) }
        var next = state.custom
        let old = next.schemes.filter { CustomLanguageSchemes.belongs($0.name, to: [name]) }
        next.schemes.removeAll { CustomLanguageSchemes.belongs($0.name, to: [name]) }
        do {
            var updated = try archive.merging(into: next)
            if !updated.schemes.contains(where: { $0.name == updated.current }) { updated.current = name }
            if let palette = updated.paletteScheme, updated.branchNames([palette]).isEmpty { updated.paletteScheme = nil }
            if !old.isEmpty { try RecentDeletions.shared.add(DeletedCollection(title: "自選分區", schemes: old)) }
            state.custom = updated
        } catch { model.error = error.localizedDescription }
    }
    private func beginExchange(_ root: String?) {
        let rows = AndroidSchemeWorkbook.exchangeRows(exported, root: root, tables: model.availableTables)
        exchange = SchemeExchangeSelection(name: root ?? ui("全部語言模板"), rows: rows)
    }
    private func beginExport(root: String?, workbook: Bool) {
        exportRoot = root
        isWorkbook = workbook
        exporting = true
    }
    private func showMap(_ roots: Set<String>) {
        let points = CollectionMap.schemes(state.custom, roots: roots, tables: model.availableTables)
        if points.isEmpty { model.error = ui("當前結果沒有可用的地圖座標。") }
        else { map = ToolMapResult(points: points) }
    }
    private func remove(_ names: Set<String>) {
        let removed = state.custom.branchNames(names)
        var snapshot = state.custom; snapshot.retainColors()
        let deletedNames = state.custom.branchNames(names)
        let removedSchemes = snapshot.schemes.filter { deletedNames.contains($0.name) }
        guard !removedSchemes.isEmpty, removedSchemes.count < state.custom.schemes.count else { return }
        do { try RecentDeletions.shared.add(DeletedCollection(title: "自選分區", schemes: removedSchemes)) }
        catch { model.error = error.localizedDescription; return }
        if state.custom.removeBranches(names) { selection.subtract(removed) }
    }

}

struct CustomSchemeEditor: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var state: LanguageSelectionState
    let originalName: String
    @State private var identity = ""
    @State private var name = ""
    @FocusState private var colorFocused: Bool
    @State private var hex = ""
    @State private var openedChild: String?
    @State private var addingChild = false
    @State private var childName = ""
    @State private var invalid = false
    @State private var map: ToolMapResult?
    @State private var selecting = false
    @State private var selection = Set<String>()
    private var children: [CustomLanguageSchemes.Scheme] {
        var seen = Set<String>()
        return state.custom.schemes.compactMap { scheme in
            guard scheme.name.hasPrefix(identity + "－"),
                  let part = scheme.name.dropFirst(identity.count + 1).split(separator: "－").first else { return nil }
            let path = identity + "－" + String(part)
            guard seen.insert(path).inserted else { return nil }
            return state.custom.schemes.first { $0.name == path } ?? .init(name: path, languages: [], colorHex: scheme.colorHex)
        }
    }
    private var index: Int? { state.custom.schemes.firstIndex { $0.name == (identity.isEmpty ? originalName : identity) } }
    private var color: Binding<Color> {
        Binding(get: { TableColors.color(CustomLanguageSchemes.validColor(hex) ?? index.map { state.custom.color(at: $0) } ?? "#808080") }, set: { value in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard UIColor(value).getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
            hex = String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        })
    }
    var body: some View {
        List {
            Section {
                HStack {
                    TextField(ui("方案"), text: $name)
                    Button(ui("改名")) {
                        let normalized = CustomLanguageSchemes.normalize(name)
                        guard let i = index, !normalized.isEmpty, !state.custom.schemes.contains(where: { $0.name == normalized && $0.name != identity }) else { invalid = true; return }
                        let old = state.custom.schemes[i].name
                        guard state.custom.rename(normalized, scheme: old) else { invalid = true; return }
                        identity = normalized; name = normalized
                    }
                }
                HStack(spacing: 8) {
                    Text(ui("方案顏色")).fixedSize()
                    Spacer(minLength: 0)
                    TextField("#RRGGBB", text: $hex).textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .multilineTextAlignment(.trailing).frame(width: 88).minimumScaleFactor(0.7).lineLimit(1)
                        .focused($colorFocused).accessibilityIdentifier("customSchemeHex")
                    ColorPicker(ui("方案顏色"), selection: color, supportsOpacity: false).labelsHidden().frame(width: 32)
                    Button(ui("保存")) {
                        guard let i = index, let value = CustomLanguageSchemes.validColor(hex) else { invalid = true; return }
                        var updated = state.custom; updated.schemes[i].colorHex = value; updated.schemes[i].inheritsColor = nil
                        state.custom = updated; hex = value; colorFocused = false
                    }.fixedSize().buttonStyle(.borderless).accessibilityIdentifier("saveCustomSchemeColor")
                }
            }
            if let i = index, !state.custom.schemes[i].languages.isEmpty {
                NavigationLink(ui("語言點顏色")) {
                    List(index.map { state.custom.schemes[$0].languages.sorted() } ?? [], id: \.self) { language in
                        if let current = index {
                            let hex = state.custom.schemes[current].languageColors?[language] ?? state.custom.color(at: current)
                            NavigationLink {
                                AnalysisColorEditor(initial: hex) { value in
                                    guard let j = index else { return }
                                    var colors = state.custom.schemes[j].languageColors ?? [:]
                                    if var records = state.custom.schemes[j].records {
                                        for i in records.indices where records[i].language == language { records[i].color = value }
                                        state.custom.schemes[j].records = records
                                    }
                                    colors[language] = value
                                    state.custom.schemes[j].languageColors = colors
                                }
                            } label: {
                                HStack { Text(language); Spacer(); AnalysisColorSwatch(hex: hex) }
                            }.swipeActions {
                                Button(ui("恢復默認")) {
                                    state.custom.schemes[current].languageColors?.removeValue(forKey: language)
                                    if var records = state.custom.schemes[current].records {
                                        for i in records.indices where records[i].language == language { records[i].color = nil }
                                        state.custom.schemes[current].records = records
                                    }
                                }
                            }
                        }
                    }.navigationTitle(ui("語言點顏色"))
                }
            }
            Section(ui("自選子分區")) {
                ForEach(children) { child in
                    HStack {
                    if selecting {
                        Button { if !selection.insert(child.name).inserted { selection.remove(child.name) } } label: {
                            Image(systemName: selection.contains(child.name) ? "checkmark.square.fill" : "square").padding(8)
                        }.buttonStyle(.borderless).accessibilityIdentifier("selectChildScheme-" + child.name)
                    }
                    Button { if selecting { if !selection.insert(child.name).inserted { selection.remove(child.name) } } else { openedChild = child.name } } label: {
                        HStack {
                            Text(child.name.components(separatedBy: "－").last ?? child.name).foregroundStyle(Color.primary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.borderless).accessibilityIdentifier("childScheme-" + child.name)
                    }
                    .contextMenu { SchemeMoveMenu(state: state, name: child.name) { model.error = $0 }; Button(ui("複製")) { state.custom.duplicateBranches([child.name], suffix: ui("副本")) } }
                    .swipeActions(edge: .trailing) {
                        Button(ui("刪除"), role: .destructive) { removeChildren([child.name]) }
                            .tint(.red)
                    }
                }.onMove { source, destination in
                    for child in children where !state.custom.schemes.contains(where: { $0.name == child.name }) { state.custom.schemes.append(child) }
                    state.custom.retainColors()
                    var ordered = children
                    ordered.move(fromOffsets: source, toOffset: destination)
                    let slots = state.custom.schemes.indices.filter { index in children.contains { $0.name == state.custom.schemes[index].name } }
                    for (slot, child) in zip(slots, ordered) { state.custom.schemes[slot] = child }
                }
                Button(ui("新建子分區")) { childName = ""; addingChild = true }.accessibilityIdentifier("newCustomSubgroup")
            }
            Section(ui("語言")) {
                if let index {
                    NavigationLink(ui("語言記錄")) { SchemeRecordsView(state: state, name: state.custom.schemes[index].name) }
                }
                LanguageDropdown(tables: model.availableTables, names: Binding(get: {
                    index.map { state.custom.schemes[$0].languages } ?? []
                }, set: { value in
                    if let i = index {
                        var removed = state.custom.schemes[i]
                        removed.colorHex = state.custom.color(at: i)
                        removed.languages.subtract(value)
                        if !removed.languages.isEmpty {
                            do { try RecentDeletions.shared.add(DeletedCollection(title: "自選分區", schemes: [removed])) }
                            catch { model.error = error.localizedDescription; return }
                        }
                        state.custom.schemes[i].languageColors = state.custom.schemes[i].languageColors?.filter { value.contains($0.key) }
                        state.custom.schemes[i].records = state.custom.schemes[i].records?.filter { value.contains($0.language) }
                        state.custom.schemes[i].languages = value
                    }
                }), state: model.customEditorSelection, inspect: { model.tableDetail = $0 }, showsDone: false, preservesHiddenSelection: true) {}
            }
        }.appPageStyle().environment(\.editMode, .constant(selecting ? .active : .inactive))
            .navigationTitle(ui("自選分區")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showMap(selecting ? selection : [identity]) } label: { Image(systemName: "map") }
                        .accessibilityLabel(ui("在地圖上顯示")).accessibilityIdentifier("customSchemeMap")
                    Button(ui(selecting ? "完成" : "編輯")) { selecting.toggle(); selection = [] }
                        .accessibilityIdentifier("editChildSchemes")
                }
            }
            .sheet(item: $map) { ToolsComparisonMap(points: $0.points, title: "自選分區") }
            .safeAreaInset(edge: .bottom) {
                if selecting {
                    HStack {
                        Button(ui("全選")) { selection = Set(children.map(\.name)) }
                        Spacer(); Text(ui("已選 ") + String(selection.count))
                        Button(ui("複製")) { state.custom.duplicateBranches(selection, suffix: ui("副本")) }.disabled(selection.isEmpty)
                        Button(ui("刪除"), role: .destructive) { removeChildren(selection) }.disabled(selection.isEmpty)
                    }.buttonStyle(.borderless).padding(12)
                        .appPanelBackground(radius: 14)
                        .padding(.horizontal).padding(.bottom, 6)
                        .accessibilityIdentifier("childSchemeSelectionActions")
                }
            }
            .navigationDestination(item: $openedChild) { path in CustomSchemeEditor(state: state, originalName: path) }
            .onAppear {
                if identity.isEmpty {
                    identity = originalName; name = originalName
                    if index == nil {
                        let current = state.custom.current
                        _ = state.custom.create(originalName)
                        state.custom.current = current
                    }
                    hex = index.map { state.custom.color(at: $0) } ?? "#808080"
                }
            }
            .alert(ui("新建子分區"), isPresented: $addingChild) {
                TextField(ui("方案"), text: $childName)
                Button(ui("取消"), role: .cancel) {}
                Button(ui("保存")) {
                    let child = CustomLanguageSchemes.normalize(childName)
                    let current = state.custom.current
                    if child.isEmpty || !state.custom.create(identity + "－" + child) { invalid = true }
                    state.custom.current = current
                }
            }
            .alert(ui("請輸入有效且不重複的名稱，或六位十六進制顏色碼。"), isPresented: $invalid) { Button(ui("好"), role: .cancel) {} }
    }
    private func showMap(_ roots: Set<String>) {
        let points = CollectionMap.schemes(state.custom, roots: roots, tables: model.availableTables)
        if points.isEmpty { model.error = ui("當前結果沒有可用的地圖座標。") }
        else { map = ToolMapResult(points: points) }
    }
    private func removeChildren(_ names: Set<String>) {
        var snapshot = state.custom; snapshot.retainColors()
        let deletedNames = state.custom.branchNames(names)
        let removedSchemes = snapshot.schemes.filter { deletedNames.contains($0.name) }
        guard !removedSchemes.isEmpty, removedSchemes.count < state.custom.schemes.count else { return }
        do { try RecentDeletions.shared.add(DeletedCollection(title: "自選分區", schemes: removedSchemes)) }
        catch { model.error = error.localizedDescription; return }
        if state.custom.removeBranches(names) { selection.subtract(names) }
    }
}

private struct SchemeMoveMenu: View {
    @ObservedObject var state: LanguageSelectionState
    let name: String
    let onError: (String) -> Void
    var body: some View {
        Menu(ui("移至分區")) {
            if name.contains("－") { Button(ui("最上層")) { move(nil) } }
            ForEach(state.custom.schemes.filter { !CustomLanguageSchemes.belongs($0.name, to: [name]) }) { scheme in
                Button(scheme.name) { move(scheme.name) }
            }
        }
    }
    private func move(_ destination: String?) {
        if !state.custom.move(name, under: destination) { onError(ui("方案名稱不能為空或重複")) }
    }
}

private struct SchemeRecordsView: View {
    @ObservedObject var state: LanguageSelectionState
    let name: String
    @AppStorage("uniqueSchemeRows") private var unique = false
    @State private var colorIndex: Int?
    @State private var error: String?
    var body: some View {
        if let i = state.custom.schemes.firstIndex(where: { $0.name == name }) {
            let scheme = state.custom.schemes[i]
            let rows = scheme.orderedRecords
            var seen = Set<String>()
            let offsets = rows.indices.filter { !unique || seen.insert(rows[$0].language).inserted }
            List {
                Toggle(ui("隱藏重複記錄"), isOn: $unique)
                ForEach(offsets, id: \.self) { offset in
                    let row = rows[offset]
                    HStack {
                        Text(row.language)
                        Spacer()
                        Button { colorIndex = offset } label: {
                            AnalysisColorSwatch(hex: row.color ?? state.custom.color(at: i))
                        }.buttonStyle(.borderless).accessibilityLabel(ui("方案顏色"))
                        Menu {
                            Button(ui("複製")) {
                                var copy = rows
                                copy.insert(row, at: offset + 1)
                                update(copy, index: i)
                            }
                            Menu(ui("移至分區")) {
                                ForEach(state.custom.schemes.filter { $0.name != name }) { target in
                                    Button(target.name) {
                                        guard let j = state.custom.schemes.firstIndex(where: { $0.name == target.name }) else { return }
                                        var copy = rows
                                        let moved = copy.remove(at: offset)
                                        var next = state.custom
                                        next.setRecords(copy, in: i)
                                        next.setRecords(next.schemes[j].orderedRecords + [moved], in: j)
                                        state.custom = next
                                    }
                                }
                            }
                            Button(ui("恢復默認")) {
                                var copy = rows; copy[offset].color = nil
                                state.custom.setRecords(copy, in: i)
                            }
                            Button(ui("刪除"), role: .destructive) {
                                var copy = rows; let removed = copy.remove(at: offset)
                                var backup = scheme
                                backup.languages = [removed.language]; backup.records = [removed]
                                backup.colorHex = state.custom.color(at: i)
                                do {
                                    try RecentDeletions.shared.add(DeletedCollection(title: "自選分區", schemes: [backup], recordIndex: offset))
                                    state.custom.setRecords(copy, in: i)
                                } catch { self.error = error.localizedDescription }
                            }
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                }.onMove { source, destination in
                    var moved = offsets.map { rows[$0] }
                    moved.move(fromOffsets: source, toOffset: destination)
                    var copy = rows
                    for (offset, row) in zip(offsets, moved) { copy[offset] = row }
                    update(copy, index: i)
                }
            }
            .navigationTitle(ui("語言記錄")).toolbar { EditButton() }
            .navigationDestination(item: $colorIndex) { offset in
                if rows.indices.contains(offset) {
                    AnalysisColorEditor(initial: rows[offset].color ?? state.custom.color(at: i)) { hex in
                        var copy = rows; copy[offset].color = hex
                        state.custom.setRecords(copy, in: i)
                    }
                }
            }
            .alert(ui("提示"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button(ui("好")) {}
            } message: { Text(error ?? "") }
        }
    }
    private func update(_ rows: [CustomLanguageSchemes.MemberRecord], index: Int) {
        var ordered = rows
        let slots = rows.map(\.position).sorted()
        for i in ordered.indices { ordered[i].position = slots[i] }
        state.custom.setRecords(ordered, in: index)
    }
}

private struct SchemeExchangeSelection: Identifiable {
    let id = UUID()
    let name: String
    let rows: [[String]]
}

private struct SchemeExchangeView: View {
    let selection: SchemeExchangeSelection
    @Environment(\.dismiss) private var dismiss
    @State private var included: Set<Int>
    @State private var references = Set<Int>()
    @State private var exporting = false
    @State private var error: String?
    init(selection: SchemeExchangeSelection) {
        self.selection = selection
        _included = State(initialValue: Set(selection.rows.indices.dropFirst()))
    }
    var body: some View {
        NavigationStack {
            List {
                if let fields = selection.rows.first {
                    Section(ui("附加檔案欄位")) {
                        ForEach(Array(fields.indices.dropFirst(3)), id: \.self) { column in
                            Toggle(ui(fields[column]), isOn: Binding(get: { references.contains(column) }, set: { selected in
                                if selected { references.insert(column) } else { references.remove(column) }
                            }))
                        }
                    }
                }
                Section {
                    HStack {
                        Button(ui("全選")) { included = Set(selection.rows.indices.dropFirst()) }
                        Spacer()
                        Button(ui("清空")) { included.removeAll() }
                    }.buttonStyle(.borderless)
                    ForEach(Array(selection.rows.indices.dropFirst()), id: \.self) { i in
                        let row = selection.rows[i]
                        Button {
                            if !included.insert(i).inserted { included.remove(i) }
                        } label: {
                            Label(row[0] + (row[1].isEmpty ? "" : " · " + row[1]), systemImage: included.contains(i) ? "checkmark.square.fill" : "square")
                        }
                    }
                } header: { Text(ui("語言記錄") + " (\(included.count))") }
            }.navigationTitle(selection.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(ui("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ui("匯出自選分區")) { exporting = true }.disabled(included.isEmpty)
                }
            }
            .exportShareSheet(isPresented: $exporting, filename: selection.name + ".xlsx", data: {
                let indices = [0, 1, 2] + references.sorted()
                let rows = ([0] + included.sorted()).map { i in indices.map { selection.rows[i][$0] } }
                return try AndroidSchemeWorkbook.writeExchange(rows)
            }, onError: { error = $0.localizedDescription })
            .alert(ui("提示"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button(ui("好")) {}
            } message: { Text(error ?? "") }
        }
    }
}
