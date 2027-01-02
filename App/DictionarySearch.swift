import SwiftUI

extension SearchMode {
    var prompt: String {
        switch self {
        case .character: return ui("請輸入漢字或 Unicode 碼")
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
struct ResultRows<Rows: RandomAccessCollection, Content: View>: View where Rows.Index == Int {
    let rows: Rows
    @ViewBuilder let content: (Rows.Element) -> Content
    @State private var count = 64

    var body: some View {
        let end = min(count, rows.count)
        ForEach(0..<end, id: \.self) { index in
            content(rows[rows.startIndex + index])
                .onAppear {
                    if index == end - 1, count == end, end < rows.count {
                        count *= 2
                    }
                }
        }
    }
}

// Hold offsets into an immutable snapshot. A broad IPA query may return
// hundreds of thousands of readings, most in one-element groups.
struct ReadingSlice: RandomAccessCollection {
    let source: [Reading]
    let firstOffset: Int
    // Singleton and contiguous groups require no per-group heap allocation.
    private(set) var endIndex = 1
    private var offsets = [Int]()
    var startIndex: Int { 0 }
    init(source: [Reading], firstOffset: Int) {
        self.source = source
        self.firstOffset = firstOffset
    }
    mutating func append(_ offset: Int) {
        if offsets.isEmpty && offset != firstOffset + endIndex {
            offsets = Array(firstOffset..<(firstOffset + endIndex))
        }
        if !offsets.isEmpty { offsets.append(offset) }
        endIndex += 1
    }
    subscript(index: Int) -> Reading { source[offsets.isEmpty ? firstOffset + index : offsets[index]] }
}

struct PreparedDictionarySearch {
    typealias Request = (String, SearchMode, String, [String]?)
    let rows: [Reading]
    let ranks: [String: Int]
    let characters: [String]
    let groups: [String: [CharacterReadingGroup]]
    let homophones: [ReadingSlice]?
    let coverage: DictionaryCoverage?

    static func run(_ request: Request, tables: [TablePackage], range: CharacterSearchRange,
                    repository: DictionaryRepository, previous: [Reading], cachedRanks: [String: Int]? = nil,
                    allLanguages: [String]? = nil, grouping: TableGrouping = .atlas,
                    schemes: CustomLanguageSchemes? = nil, homophonesOnly: Bool = false) async throws -> Self {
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
        let ranks = cachedRanks ?? ResultOrdering.ranks(tables, grouping: grouping, schemes: schemes)
        var readings = DictionaryPronunciations.expanded(matches, pronunciationQuery: mode == .pronunciation ? input : nil)
        if homophonesOnly && mode == .pronunciation {
            let target = PronunciationTerm(input).text
            let formats = SelectedReadingFields()
            readings = try readings.filter { row in
                try Task.checkCancellation()
                let keys = formats.values(row.pronunciation, language: row.language, phoneticOnly: true)
                    ?? [DictionaryPronunciations.homophoneKey(row.pronunciation, language: row.language)]
                return keys.contains { $0 == input || PronunciationTerm($0).text == target }
            }
        }
        let sorted = ResultOrdering.sorted(readings, ranks: ranks)
        let rows = previous.isEmpty ? sorted : previous + sorted
        try Task.checkCancellation()
        let scope = selection ?? (language.isEmpty ? (allLanguages ?? tables.map(\.name)) : [language])
        let coverage = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil : try DictionaryCoverage(scope: scope, ranks: ranks, rows: rows)
        return Self(rows: rows, ranks: ranks, characters: choices, groups: mode == .pronunciation ? [:] : CharacterResults.index(rows),
                    homophones: mode == .pronunciation ? groupPronunciations(rows) : nil, coverage: coverage)
    }

    static func groupPronunciations(_ rows: [Reading]) -> [ReadingSlice] {
        struct Key: Hashable { let language: String; let pronunciation: String }
        var positions = [Key: Int](), groups = [ReadingSlice]()
        for (i, row) in rows.enumerated() {
            if i.isMultiple(of: 512), Task.isCancelled { return [] }
            let value = Key(language: row.language, pronunciation: row.pronunciation)
            if let group = positions[value] { groups[group].append(i) }
            else {
                positions[value] = groups.count
                groups.append(ReadingSlice(source: rows, firstOffset: i))
            }
        }
        return groups
    }
}
