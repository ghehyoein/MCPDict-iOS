import SwiftUI

extension SearchMode {
    var prompt: String {
        switch self {
        case .character: return ui("請輸入漢字")
        case .pronunciation: return ui("請輸入讀音")
        case .note: return ui("請輸入註釋")
        }
    }
}

struct QueryButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text(ui("查詢")).foregroundStyle(AppAccent.color) }
            .buttonStyle(.borderless).fixedSize()
    }
}

// Bound the number of row identities List has to resolve before it can show
// the first screen. Extend only on demand, keeping all results for copy/map.
struct ResultRows<Element, Content: View>: View {
    let rows: [Element]
    @ViewBuilder let content: (Element) -> Content
    @State private var count = 64

    var body: some View {
        let end = min(count, rows.count)
        ForEach(0..<end, id: \.self) { index in
            content(rows[index])
                .onAppear {
                    if index == end - 1, count == end, end < rows.count {
                        count += 128
                    }
                }
        }
    }
}

struct PreparedDictionarySearch {
    typealias Request = (String, SearchMode, String, [String]?)
    let rows: [Reading]
    let characters: [String]
    let groups: [String: [CharacterReadingGroup]]
    let homophones: [[Reading]]?
    let notes: [CharacterReadingGroup]?

    static func run(_ request: Request, tables: [TablePackage], range: CharacterSearchRange,
                    repository: DictionaryRepository, previous: [Reading]) async throws -> Self {
        let (input, mode, language, selection) = request
        try Task.checkCancellation()
        var choices = [String]()
        let matches: [Reading]
        if mode == .character {
            choices = CharacterVariants.pickerChoices(input)
            let searchable = try await CharacterRangeIndex.shared.filter(choices, range: range)
            matches = try await repository.searchAllCharacters(searchable.joined(), language: language, languages: selection)
        } else {
            let found = try await repository.searchAll(input, mode: mode, language: language, languages: selection)
            matches = mode == .pronunciation ? try await CharacterRangeIndex.shared.filter(found, range: range) : found
            if mode == .note {
                var seen = Set<String>()
                for row in found {
                    try Task.checkCancellation()
                    for char in row.characters where !char.isWhitespace {
                        let value = String(char)
                        if seen.insert(value).inserted { choices.append(value) }
                    }
                }
            }
        }
        try Task.checkCancellation()
        let ranks = ResultOrdering.ranks(tables, namespace: "dictionary")
        let sorted = ResultOrdering.sorted(matches, ranks: ranks)
        let rows = previous.isEmpty ? sorted : previous + sorted
        try Task.checkCancellation()
        return Self(rows: rows, characters: choices, groups: mode == .pronunciation ? [:] : CharacterResults.index(rows),
                    homophones: mode == .pronunciation ? groupPronunciations(rows) : nil,
                    notes: mode == .note ? groupNotes(rows) : nil)
    }

    static func groupPronunciations(_ rows: [Reading]) -> [[Reading]] {
        struct Key: Hashable { let language: String; let pronunciation: String }
        var positions = [Key: Int](), groups = [[Reading]]()
        for row in rows {
            let key = Key(language: row.language, pronunciation: row.pronunciation)
            if let i = positions[key] { groups[i].append(row) }
            else { positions[key] = groups.count; groups.append([row]) }
        }
        return groups
    }

    static func groupNotes(_ rows: [Reading]) -> [CharacterReadingGroup] {
        var seen = Set<String>()
        let grouped = Dictionary(grouping: rows, by: \.language)
        return rows.compactMap { row in
            guard seen.insert(row.language).inserted else { return nil }
            return CharacterReadingGroup(character: "", language: row.language, readings: grouped[row.language] ?? [])
        }
    }
}
