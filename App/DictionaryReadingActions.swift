import SwiftUI

struct DictionaryReadingActions: View {
    let reading: Reading
    @EnvironmentObject private var model: AppModel
    @AppStorage("toneStyle") private var toneStyle = "baSheng"
    @AppStorage("pitchStyle") private var pitchStyle = "curve"
    var body: some View {
        Menu {
            Text(reading.characters)
            Button(ui("複製")) {
                UIPasteboard.general.string = ToneDisplay.text(reading.pronunciation, table: model.table(named: reading.language),
                                                              style: toneStyle, pitch: pitchStyle)
            }
            let readings = reading.pronunciation.components(separatedBy: "\t").filter { !$0.isEmpty }
            if readings.count == 1, let first = readings.first {
                Button(ui("反查同音字")) { lookup(first) }
            } else {
                Menu(ui("反查同音字")) {
                    ForEach(Array(readings.enumerated()), id: \.offset) { _, value in Button(value) { lookup(value) } }
                }
            }
            Button(ui("語言點")) { model.tableDetail = model.table(named: reading.language) }
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel(ui("讀音選項")).buttonStyle(.borderless)
    }
    private func lookup(_ value: String) {
        model.languageSelection.kind = .language
        model.selectLanguages([reading.language])
        LanguageSelectionCache().save([reading.language], for: model.languageSelection.key)
        model.mode = .pronunciation; model.query = value
        QueryHistory.record(value, mode: .pronunciation, namespace: "dictionary")
        Task { await model.search() }
    }
}
