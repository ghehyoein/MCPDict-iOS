import SwiftUI

struct CharacterReadingGroup: Identifiable {
    let character: String
    let language: String
    let readings: [Reading]
    var id: String { character + "\u{0}" + language }
}

enum CharacterResults {
    static func index(_ rows: [Reading]) -> [String: [CharacterReadingGroup]] {
        var values = [String: [String: [Reading]]](), order = [String: [String]]()
        for row in rows {
            if !row.characters.isEmpty && !row.characters.contains(where: { $0.isWhitespace }) {
                let character = row.characters
                if values[character]?[row.language] == nil { order[character, default: []].append(row.language) }
                values[character, default: [:]][row.language, default: []].append(row)
                continue
            }
            for character in Set(row.characters.split(whereSeparator: { $0.isWhitespace }).map(String.init)) {
                if values[character]?[row.language] == nil { order[character, default: []].append(row.language) }
                values[character, default: [:]][row.language, default: []].append(Reading(id: row.id, characters: character, language: row.language, pronunciation: row.pronunciation, note: row.note))
            }
        }
        var result = [String: [CharacterReadingGroup]]()
        for (character, languages) in order {
            result[character] = languages.map { CharacterReadingGroup(character: character, language: $0, readings: values[character]?[$0] ?? []) }
        }
        return result
    }
    static func characters(_ input: String) -> [String] {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.uppercased().hasPrefix("U+"), let code = UInt32(value.dropFirst(2), radix: 16), let scalar = UnicodeScalar(code) { value = String(scalar) }
        var seen = Set<String>()
        return value.map(String.init).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0).inserted }
    }
    static func groups(_ rows: [Reading], character: String) -> [CharacterReadingGroup] {
        let matching = rows.filter { $0.characters.split(whereSeparator: { $0.isWhitespace }).contains(Substring(character)) }
        var order = [String](), grouped = [String: [Reading]]()
        for row in matching {
            if grouped[row.language] == nil { order.append(row.language) }
            grouped[row.language, default: []].append(Reading(id: row.id, characters: character, language: row.language, pronunciation: row.pronunciation, note: row.note))
        }
        return order.map { CharacterReadingGroup(character: character, language: $0, readings: grouped[$0] ?? []) }
    }
}

struct CharacterResultsView: View {
    @EnvironmentObject var model: AppModel
    let current: String
    @EnvironmentObject private var selector: LanguageSelectionState
    @AppStorage("uniqueSchemeRows") private var unique = false
    @AppStorage("colorScheme") private var palette = "atlas"
    var body: some View {
        Group {
            let matches = model.characterGroups(current)
            let groups = selector.kind == .custom ? selector.custom.inDisplayOrder(matches, language: { $0.language }, unique: unique) : matches
            if groups.isEmpty { SystemText(ui("此字在已下載字表中沒有讀音"), color: .secondaryLabel) }
            ResultRows(rows: groups) { group in
                HStack(alignment: .top, spacing: 12) {
                    Button { model.tableDetail = model.table(named: group.language) } label: { LanguageBadge(name: group.language, table: model.table(named: group.language), grouping: palette == "atlas" ? .atlas : .dictionary) }.buttonStyle(.plain)
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(group.readings) { reading in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack { FavoriteButton(reading: reading); PronunciationView(raw: reading.pronunciation, table: model.table(named: reading.language), wrapReadings: true).font(.title3).contentShape(Rectangle()).textSelection(.enabled).accessibilityIdentifier("dictionary-reading-" + reading.language); DictionaryReadingActions(reading: reading) }
                                if !reading.displayNote.isEmpty { SystemText(reading.displayNote, color: .secondaryLabel).font(.subheadline) }
                            }

                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.vertical, 5)
            }
        }
    }
}

struct MergedNotesView: View {
    @EnvironmentObject private var selector: LanguageSelectionState
    @AppStorage("uniqueSchemeRows") private var unique = false
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let groups = model.mergedNotes()
        let display = selector.kind == .custom ? selector.custom.inDisplayOrder(groups, language: { $0.language }, unique: unique) : groups
        ResultRows(rows: display) { group in
            let language = group.language
            Button { model.tableDetail = model.table(named: language) } label: {
                LanguageBadge(name: language, table: model.table(named: language))
            }.buttonStyle(.borderless)
            ResultRows(rows: group.readings) { row in
                VStack(alignment: .leading) {
                    HStack(alignment: .firstTextBaseline) {
                        FavoriteButton(reading: row)
                        DictionaryReadingActions(reading: row)
                        if row.characters != "□" { Text("[" + row.characters + "]").bold().textSelection(.enabled) }
                        PronunciationView(raw: row.pronunciation, table: model.table(named: language), wrapReadings: true)
                    }
                    if !row.displayNote.isEmpty { SystemText(row.displayNote, color: .secondaryLabel) }
                }
            }
        }
    }
}
