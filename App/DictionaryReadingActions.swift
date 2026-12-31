import SwiftUI

struct DictionaryReadingActions: View {
    let reading: Reading
    var mapSubmission: Set<String>? = nil
    var cellCharacter: String? = nil
    private var target: Reading {
        guard let cellCharacter else { return reading }
        return Reading(id: reading.id, characters: cellCharacter, language: reading.language,
                       pronunciation: reading.pronunciation, note: reading.note)
    }
    @Environment(\.dismiss) private var dismiss
    @State private var homophoneTable: TablePackage?
    @EnvironmentObject private var model: AppModel
    @AppStorage("toneStyle") private var toneStyle = "baSheng"
    @AppStorage("pitchStyle") private var pitchStyle = "curve"
    var body: some View {
        Menu {
            Button(title("複製該語言中「%@」的讀音")) { copy([reading], plain: true) }
            Button(title("複製該語言中「%@」的所有讀音")) { copyAll(local: true, references: false) }
            Button(title("複製「%@」")) { UIPasteboard.general.string = reading.characters }
            Button(title("複製「%@」的所有讀音")) { copyAll(local: false, references: false) }
            Button(title("複製該語言中「%@」的讀音及字表來源")) { copyAll(local: true, references: true) }
            Button(title("複製「%@」的所有讀音及字表來源")) { copyAll(local: false, references: true) }
            Button(ui("在同音字表中顯示")) {
                homophoneTable = model.table(named: reading.language)
            }.accessibilityIdentifier("showInHomophoneTable")
            let readings = reading.pronunciation.components(separatedBy: "\t").filter { !$0.isEmpty }
            if readings.count == 1, let first = readings.first {
                Button(ui("反查同音字")) { lookup(first) }
            } else {
                Menu(ui("反查同音字")) {
                    ForEach(Array(readings.enumerated()), id: \.offset) { _, value in Button(value) { lookup(value) } }
                }
            }
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel(ui("讀音選項")).buttonStyle(.borderless)
        .sheet(item: $homophoneTable) { table in
            NavigationStack {
                HomophoneTableView(table: table, target: target)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(ui("完成")) { homophoneTable = nil }
                        }
                    }
            }
        }
    }
    private func title(_ key: String) -> String {
        ui(key).replacingOccurrences(of: "%@", with: reading.characters)
    }
    private func copyAll(local: Bool, references: Bool) {
        let keys = CharacterResults.characters(reading.characters)
        let choices = CharacterVariants.pickerChoices(reading.characters)
        Task {
            do {
                let matches = try await model.readingsForCopy(choices, language: local ? reading.language : nil,
                                                              submittedNames: mapSubmission)
                let variants = Set(choices)
                let rows = matches.compactMap { row -> Reading? in
                    let candidates = row.characters.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                    guard let match = candidates.first(where: keys.contains) ?? candidates.first(where: variants.contains) else { return nil }
                    return Reading(id: row.id, characters: match, language: row.language, pronunciation: row.pronunciation, note: row.note)
                }
                copy(rows.isEmpty ? [reading] : rows, references: references)
            } catch { model.error = error.localizedDescription }
        }
    }
    private func copy(_ rows: [Reading], plain: Bool = false, references: Bool = false) {
        UIPasteboard.general.string = ReadingCopy.render(rows, plain: plain, references: references,
                                                        style: toneStyle, pitch: pitchStyle, table: model.table(named:))
    }
    private func lookup(_ value: String) {
        if mapSubmission != nil {
            dismiss()
            model.dictionaryWords = false
            model.activeTab = 0
        }
        model.languageSelection.kind = .language
        model.selectLanguages([reading.language])
        LanguageSelectionCache().save([reading.language], for: model.languageSelection.key)
        model.mode = .pronunciation; model.query = value
        QueryHistory.record(value, mode: .pronunciation, namespace: "dictionary")
        Task { await model.search() }
    }
}

enum ReadingCopy {
    static func render(_ rows: [Reading], plain: Bool, references: Bool, style: String, pitch: String,
                       table: (String) -> TablePackage?) -> String {
        var lines = [String](), sources = [String](), seen = Set<String>()
        var previous = ""
        for row in DictionaryPronunciations.expanded(rows) {
            let info = table(row.language)
            let reading = ToneDisplay.text(row.pronunciation, table: info, style: style, pitch: pitch)
            if plain { return reading }
            let label = "[" + row.language + "] "
            if references {
                lines.append((previous == row.language ? " " : label) + reading + row.note)
                if previous != row.language {
                    for key in ["字表來源", "參考文獻"] {
                        guard let raw = info?.metadata?[key], raw != "null" else { continue }
                        for line in MetadataText.plain(raw).components(separatedBy: .newlines) {
                            let source = line.trimmingCharacters(in: .whitespaces)
                            if !source.isEmpty && seen.insert(source).inserted { sources.append(source) }
                        }
                    }
                }
            } else {
                let note = row.note.isEmpty ? "" : "{" + row.note + "}"
                lines.append(label + row.characters + " " + reading + note)
            }
            previous = row.language
        }
        if !sources.isEmpty { lines += ["", ui("參考資料")] + sources }
        return lines.joined(separator: "\n")
    }
}
