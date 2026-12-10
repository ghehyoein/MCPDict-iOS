import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("uiLanguage") private var uiLanguage = "hant"
    @AppStorage("glyphStandard") private var glyphStandard = ""
    @AppStorage(AppTypography.interfaceKey) private var fontSize = 17.0
    @AppStorage(AppTypography.mapKey) private var mapSize = 16.0
    @AppStorage(AppTypography.readingKey) private var readingSize = 16.0
    @AppStorage("dictionaryTitle") private var dictionaryTitle = ""
    @State private var confirmReset = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink { DataView() } label: { Text(ui("字表下載")) }
                }
                Section {
                    NavigationLink { ReferenceSettingsView() } label: { Text(ui("字頭資料顯示")).foregroundStyle(.primary) }
                    NavigationLink(ui("讀音格式")) { ReadingFormatSettingsView() }
                } header: { Text(ui("字頭資料顯示") + " / " + ui("讀音格式")).foregroundStyle(.primary) }
                FavoriteSettingsSection()


                Section {
                    Picker(ui("顯示語言"), selection: $uiLanguage) {
                        Text(verbatim: "简体中文").tag("hans")
                        Text(verbatim: "元來是正體ɵɤ̞ɵ(").tag("hant")
                        Text(verbatim: "日本語").tag("ja")
                        Text(verbatim: "English").tag("en")
                    }.pickerStyle(.menu).accessibilityIdentifier("interfaceLanguagePicker")
                    Picker(ui("字形標準"), selection: $glyphStandard) {
                        ForEach(GlyphStandard.allCases) { Text(ui($0.title)).tag($0.rawValue) }
                    }.pickerStyle(.menu).accessibilityIdentifier("glyphStandardPicker")
                } header: { Text(ui("顯示語言") + " / " + ui("字形標準")).foregroundStyle(.primary) }
                Section(ui("字體大小")) {
                    sizeSlider("地圖語言點", $mapSize, range: 5...25, identifier: "mapSizeSlider", sample: 0)
                    sizeSlider("地圖搜索結果", $readingSize, range: 5...25, identifier: "mapReadingSlider", sample: 1)
                    sizeSlider("顯示介面", $fontSize, range: 14...26, identifier: "fontSizeSlider", sample: 2)
                }
                Section(ui("界面外觀")) {
                    NavigationLink(ui("選擇字體")) { DictionaryFontSettings() }
                    LabeledContent(ui("自訂標題")) { TextField(ui("漢字音典"), text: $dictionaryTitle).multilineTextAlignment(.trailing) }
                    option(ui("跟隨系統"), value: "system", selection: $appearance)
                    option(ui("淺色"), value: "light", selection: $appearance)
                    option(ui("深色"), value: "dark", selection: $appearance)
                }
                MapSettingsSection()
                Section {
                    NavigationLink(ui("最近刪除")) { RecentDeletionsView() }
                        .accessibilityIdentifier("recentDeletionsSettings")
                    NavigationLink(ui("清理快取")) { CacheSettingsView() }
                        .accessibilityIdentifier("cacheSettings")
                    NavigationLink(ui("聯繫方式")) { ContactView() }
                        .accessibilityIdentifier("contactSettings")
                    NavigationLink(ui("使用說明")) {
                        List {
                            Section(ui("字表下載")) { Text(ui("在設定的字表下載頁更新目錄、選擇語言點並下載。已下載的字表可離線查詢。")) }
                            Section(ui("字典")) {
                                Text(ui("從鍵盤按鈕選擇辭典或字形編碼。點一個候選字，即可在字典查它的讀音。"))
                                Text(ui("在排列選單切換列表和表格。表格的分享按鈕可複製或匯出 TSV，並可選擇包含註釋。"))
                            }
                            Section(ui("自選分區")) { Text(ui("在生字本內管理自選分區。純文字可備份分區；Excel 可與安卓版交換語言記錄及配色。")) }
                        }.textSelection(.enabled).navigationTitle(ui("使用說明")).navigationBarTitleDisplayMode(.inline)
                    }
                    NavigationLink(ui("關於")) { AboutView() }
                        .accessibilityIdentifier("aboutSettings")
                    NavigationLink(ui("友情連結")) { RelatedLinksView() }
                        .accessibilityIdentifier("relatedLinksSettings")
                }
                Section {
                    Button(ui("還原默認設定"), role: .destructive) { confirmReset = true }
                        .foregroundStyle(.red).accessibilityIdentifier("resetSettings")
                }
            }.navigationDestination(isPresented: $model.openTableDownloads) { DataView() }
            .appPageStyle().navigationTitle(ui("設定")).onAppear { mapSize = min(25, max(5, mapSize)) }
        }
        .alert(ui("是否還原默認設定？"), isPresented: $confirmReset) {
            Button(ui("取消"), role: .cancel) {}
            Button(ui("還原"), role: .destructive) { model.resetSettings() }
        }
    }
    private func sizeSlider(_ label: String, _ size: Binding<Double>, range: ClosedRange<Double>, identifier: String, sample: Int) -> some View {
        VStack(alignment: .leading) {
            HStack {
                SystemText(ui(label), pointSize: CGFloat(fontSize))
                Spacer()
                if sample == 0 {
                    let table = model.availableTables.first { $0.name == "通東呂四" }
                    Button { model.tableDetail = table } label: {
                        LanguageBadge(name: "通東呂四", table: table).environment(\.mapLabelSize, mapSize)
                    }.buttonStyle(.plain).disabled(table == nil)
                } else if sample == 1 {
                    HStack(spacing: 0) { SystemText(ToneDisplay.previewCharacter, pointSize: CGFloat(readingSize)); PronunciationView(raw: ToneDisplay.previewReading, table: ToneDisplay.previewTable, pointSize: readingSize, scrollable: false) }
                } else { SystemText(ui("漢字音典"), pointSize: CGFloat(fontSize)) }
            }
            Slider(value: size, in: range) { Text(ui(label)) }.accessibilityIdentifier(identifier)
        }.alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
    private func option(_ title: String, value: String, selection: Binding<String>) -> some View {
        Button { selection.wrappedValue = value } label: {
            HStack {
                Text(verbatim: title).foregroundStyle(.primary)
                Spacer()
                if selection.wrappedValue == value { Image(systemName: "checkmark") }
            }.contentShape(Rectangle())
        }.accessibilityIdentifier(title)
    }
}

