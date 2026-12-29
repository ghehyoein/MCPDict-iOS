import SwiftUI

/// Both map sources use the same buttons, with their own camera and catalogue.
struct MapToolbar: ToolbarContent {
    @Binding var style: String
    let center: TableLocation?
    let busy: Bool
    var tones = false
    let openSettings: (() -> Void)?
    let closeSelection: () -> Void
    let updateCatalog: () -> Void
    let overview: () -> Void

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let openSettings {
                Button(ui(tones ? "聲調格局設定" : "設定"), systemImage: "gearshape") {
                    closeSelection()
                    openSettings()
                }
                .accessibilityIdentifier(tones ? "mapToneSettings" : "mapSettings")
            }
            Menu {
                Picker(ui("底圖"), selection: $style) {
                    ForEach(BaseMapStyle.allCases) { Text(ui($0.title)).tag($0.rawValue) }
                }
                if let center { ExternalMapMenu(location: center, name: ui("地圖中心")) }
                Divider()
                Button(ui("更新目錄"), systemImage: "arrow.clockwise", action: updateCatalog)
                    .disabled(busy)
            } label: { Image(systemName: "square.3.layers.3d") }
            .accessibilityLabel(ui("地圖選項")).accessibilityIdentifier("mapOptions")
            .simultaneousGesture(TapGesture().onEnded { closeSelection() })
            Button(ui("全覽"), systemImage: "arrow.up.left.and.arrow.down.right") {
                closeSelection()
                overview()
            }
            .disabled(center == nil)
            .accessibilityIdentifier("mapOverview")
        }
    }
}

struct MapDisplaySettings: View {
    @Environment(\.dismiss) private var dismiss
    @Binding private var notes: MapNoteMode
    @Binding private var showUnmatched: Bool
    @State private var draftNotes: MapNoteMode
    @State private var draftUnmatched: Bool

    init(notes: Binding<MapNoteMode>, showUnmatched: Binding<Bool>) {
        _notes = notes
        _showUnmatched = showUnmatched
        _draftNotes = State(initialValue: notes.wrappedValue)
        _draftUnmatched = State(initialValue: showUnmatched.wrappedValue)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(ui("顯示")) {
                    Picker(ui("註釋顯示"), selection: $draftNotes) {
                        ForEach(MapNoteMode.allCases, id: \.self) { Text(ui($0.rawValue)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("mapNotes")
                    .accessibilityValue(ui(draftNotes.rawValue))
                    Toggle(ui("在地圖上顯示未查到結果的語言點"), isOn: $draftUnmatched)
                        .accessibilityIdentifier("mapShowUnmatchedToggle")
                }
                Button(ui("恢復默認")) {
                    draftNotes = .onTap
                    draftUnmatched = MapVisibilityPreference.defaultValue
                }
            }
            .appPageStyle().navigationTitle(ui("設定")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ui("完成")) { dismiss() }.accessibilityIdentifier("mapSettingsDone")
                }
            }
        }
        // Commit once, including when the sheet is swiped away.
        .onDisappear {
            if notes != draftNotes { notes = draftNotes }
            if showUnmatched != draftUnmatched { showUnmatched = draftUnmatched }
        }
    }
}
