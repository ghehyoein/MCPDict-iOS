import SwiftUI

struct SelectionMenuButton: View {
    let count: Int
    let entryID: String
    @Binding var expanded: Bool
    var body: some View {
        Button { expanded.toggle() } label: {
            HStack { Text(ui("已選 \(count) 個語言點")); Spacer(); Image(systemName: expanded ? "chevron.up" : "chevron.down") }.contentShape(Rectangle())
        }.buttonStyle(.borderless).accessibilityIdentifier(entryID)
    }
}

// SwiftUI clips row-level overlays in a List. Anchor the menu to the button
// and render it above the list so opening it never resizes the result rows.
private struct LanguageMenuAnchor: PreferenceKey {
    struct Entry {
        let button: Anchor<CGRect>
        let menu: AnyView
    }
    static var defaultValue: Entry? { nil }
    static func reduce(value: inout Entry?, nextValue: () -> Entry?) {
        value = nextValue() ?? value
    }
}

extension View {
    func languageMenuOverlay(expanded: Binding<Bool>) -> some View {
        overlayPreferenceValue(LanguageMenuAnchor.self) { entry in
            if let entry, expanded.wrappedValue {
                GeometryReader { geometry in
                    let button = geometry[entry.button]
                    let top = max(0, button.maxY + 8)
                    let room = max(0, geometry.size.height - top)
                    if button.maxY > 0, room > 0 {
                        Color.clear.contentShape(Rectangle())
                            .frame(height: room).offset(y: top)
                            .onTapGesture { expanded.wrappedValue = false }
                        ViewThatFits(in: .vertical) {
                            entry.menu.fixedSize(horizontal: false, vertical: true)
                            ScrollView { entry.menu }.scrollDismissesKeyboard(.interactively)
                        }
                        .frame(width: button.width, height: room, alignment: .top)
                        .offset(x: button.minX, y: top)
                    }
                }
            }
        }
    }
}

struct LanguageSelectionPanel: View {
    let tables: [TablePackage]
    @Binding var names: Set<String>
    @ObservedObject var state: LanguageSelectionState
    let entryID: String
    var inspect: ((TablePackage) -> Void)? = nil
    var finished: () -> Void = {}
    var floatsOverResults = false
    var alwaysExpanded = false
    var languageOnly = false
    var singleSelection = false
    var submitted: (() -> Void)? = nil
    @AppStorage("colorScheme") private var palette = "atlas"
    @State private var restored = false
    @State private var paletteInfo = false
    private let cache = LanguageSelectionCache()
    private var chosen: Binding<Set<String>> {
        Binding(get: { state.kind == .custom ? state.custom.selected : names }, set: {
            if state.kind == .custom { state.custom.selectCurrent($0); syncCustom() }
            else { names = $0; cache.save($0, for: state.key) }
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if alwaysExpanded {
                Text(ui("已選 \(names.count) 個語言點")).foregroundStyle(AppAccent.color).accessibilityIdentifier(entryID)
            } else if floatsOverResults {
                let menu = state.expanded ? AnyView(controls.environmentObject(state)) : nil
                SelectionMenuButton(count: names.count, entryID: entryID, expanded: $state.expanded)
                    .anchorPreference(key: LanguageMenuAnchor.self, value: .bounds) { button in
                        menu.map { LanguageMenuAnchor.Entry(button: button, menu: $0) }
                    }
            } else {
                SelectionMenuButton(count: names.count, entryID: entryID, expanded: $state.expanded)
            }
            if alwaysExpanded || (state.expanded && !floatsOverResults) { controls }
        }
        .onAppear { if languageOnly { state.kind = .language }; restoreInitial() }
        .onChange(of: tables) { old, current in
            if restored, state.namespace == "wordDownloads", state.kind != .custom,
               let saved = cache.load(state.key) {
                // Each host can finish at a different time. Restore only points
                // newly available, keeping edits to the already visible rows.
                let added = Set(current.map(\.name)).subtracting(old.map(\.name))
                names.formUnion(restoredNames(saved.intersection(added)))
            }
            restoreInitial()
            syncCustom()
        }
        .onChange(of: state.custom) { _, _ in syncCustom() }
        .onChange(of: state.flags) { _, _ in syncCustom() }
        .onChange(of: state.includeTransitions) { _, _ in syncCustom() }
        .onChange(of: state.grouping) { _, _ in syncCustom() }
        .environmentObject(state)
    }
    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !languageOnly { Picker(ui("檢索選項"), selection: Binding(get: { state.kind }, set: { mode in
                // Read the destination cache before changing shared controls. Child
                // refreshes must not overwrite it with the previous mode's names.
                let saved = cache.load(state.namespace + "." + mode.rawValue) ?? []
                state.kind = mode
                names = state.kind == .custom ? customNames : restoredNames(saved)
                cache.save(names, for: state.key)
            })) {
                ForEach(MapSearchKind.allCases) { Text(compactUI($0.rawValue)).tag($0) }
            }.pickerStyle(.segmented).labelsHidden() }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    filters
                    Spacer(minLength: 0)
                    paletteButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) { filters }
                    HStack { Spacer(); paletteButtons }
                }
            }
            .alert(ui("顯示顏色"), isPresented: $paletteInfo) {
                Button(ui("好"), role: .cancel) {}
            } message: { Text(ui("此開關切換語言點顯示顏色。「地」使用地圖集二分區配色，「音」使用音典分區配色")) }
            if state.kind == .custom { CustomSchemeControls(state: state) }
            LanguageDropdown(tables: tables, names: chosen, state: state, inspect: inspect, palette: palette == "dictionary" ? .dictionary : .atlas, showsDone: !alwaysExpanded, singleSelection: singleSelection, submitted: submitted) {
                state.expanded = false; finished()
            }.id(state.key)
        }.padding(10).appPanelBackground(radius: 8)
    }
    private var filters: some View {
        HStack(spacing: 10) {
                visibilityPicker("方言島", $state.flags.islandMode)
                visibilityPicker("歷史音", $state.flags.historyMode)
                if state.kind == .region && state.grouping == .dictionary { TransitionToggle(state: state) }
        }.font(.body).fixedSize()
    }
    @ViewBuilder private var paletteButtons: some View {
                PaletteControls()
                Button { paletteInfo = true } label: { Image(systemName: "info.circle").foregroundStyle(Color(uiColor: AppTheme.info)) }
                    .buttonStyle(.plain).accessibilityLabel(ui("顏色切換說明"))
    }
    private func visibilityPicker(_ title: String, _ value: Binding<LanguageVisibility>) -> some View {
        Menu {
            Picker(ui(title), selection: value) {
                ForEach(LanguageVisibility.allCases, id: \.self) { Text(ui($0.title)).tag($0) }
            }
        } label: {
            HStack(spacing: 2) {
                Text(compactUI(title)).lineLimit(1).fixedSize()
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
        }.accessibilityIdentifier("visibility-" + title)
    }

    private var customNames: Set<String> {
        restoredNames(state.custom.selected)
    }
    private func syncCustom() { if state.kind == .custom { names = customNames } }
    private func restoreInitial() {
        guard !restored, !tables.isEmpty else { return }
        names = state.kind == .custom ? customNames : restoredNames(cache.load(state.key) ?? names)
        // The word catalogue can be temporarily incomplete when one host
        // is offline. Only an explicit selection should overwrite saved points.
        if state.namespace != "wordDownloads" { cache.save(names, for: state.key) }
        restored = true
    }
    private func restoredNames(_ saved: Set<String>) -> Set<String> {
        var eligible = state.scope.eligible(tables.filter(state.flags.matches), grouping: state.grouping, roles: state.roles)
        if state.grouping == .dictionary && state.includeTransitions {
            eligible = eligible.filter(DictionaryTransitions(tables: tables).hasTransition)
        }
        return saved.intersection(Set(eligible.map(\.name)))
    }
}

struct TransitionToggle: View {
    @ObservedObject var state: LanguageSelectionState
    var body: some View {
        Button { state.includeTransitions.toggle() } label: {
            HStack(spacing: 0) {
                Image(systemName: state.includeTransitions ? "checkmark.square.fill" : "square")
                Text(ui("過渡色"))
            }.fixedSize().contentTransition(.identity)
                .transaction { $0.animation = nil; $0.disablesAnimations = true }
        }.buttonStyle(StaticCheckboxButtonStyle()).accessibilityIdentifier("includeDictionaryTransitions")
    }
}

// Keep checkbox labels at their normal tint while pressed; the system borderless
// style otherwise fades the whole label independently of its content transaction.
struct StaticCheckboxButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(.tint)
    }
}
