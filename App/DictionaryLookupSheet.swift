import SwiftUI

// A page can end in the middle of a character's dictionary entries.
// Preserve the SQL order and use the row count, not the character count, for OFFSET.
struct LookupBookPages {
    private(set) var characters = [String]()
    private(set) var entries = [String: [[String: String]]]()
    private(set) var count = 0

    mutating func append(_ page: ArraySlice<[String: String]>) {
        for hit in page {
            guard let character = hit["hz"] else { continue }
            if entries[character] == nil { characters.append(character) }
            entries[character, default: []].append(hit)
        }
        count += page.count
    }
}

struct DictionaryLookupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @StateObject private var selector = LanguageSelectionState(namespace: "dictionaryInput")
    @FocusState private var focused: Bool
    @State private var input: String
    @State private var field = "全部辭典"
    @State private var language = ""
    @AppStorage(CharacterSearchRange.preferenceKey) private var characterRange = ""
    @State private var hits = [[String: String]]()
    @State private var books = LookupBookPages()
    @State private var active = ""
    @State private var task: Task<Void, Never>?
    @State private var more = false
    @State private var busy = false
    @State private var failure: String?
    @State private var generation = 0
    private let choose: (String, String?) -> Void

    init(initial: String, choose: @escaping (String, String?) -> Void) {
        _input = State(initialValue: initial)
        self.choose = choose
    }
    private func title(_ key: String) -> String {
        let titles = ["說文": "說文解字", "康熙": "康熙字典", "匯纂": "古音匯纂", "漢大": "漢語大字典"]
        return ui(titles[key] ?? key)
    }
    private var isBook: Bool { field == "全部辭典" || CharacterReference.books.contains(field) }
    private var prompt: String {
        switch field {
        case "異體字", "字形變體", "讀音候選": return ui("請輸入漢字")
        case "部件檢索", "字形描述", "兩分": return ui("請輸入部件")
        case "總筆畫數": return ui("請輸入總筆畫數")
        case "部首餘筆": return ui("請輸入部首餘筆")
        case "五筆畫": return ui("請輸入筆順")
        default: return ui(isBook ? "請輸入漢字" : "請輸入編碼")
        }
    }
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField(prompt, text: $input).queryInputBox().textInputAutocapitalization(.never)
                    .autocorrectionDisabled().focused($focused).submitLabel(.search)
                    .onSubmit { search() }.accessibilityIdentifier("lookupInput")
                QueryButton { search() }.accessibilityIdentifier("lookupSubmit")
            }.padding(.horizontal)
            HStack {
                Menu {
                    Picker(ui("查詢方式"), selection: $field) {
                        Section {
                            Text(ui("全部辭典")).tag("全部辭典")
                            ForEach(CharacterReference.books, id: \.self) { Text(title($0)).tag($0) }
                        }
                        Section {
                            ForEach(CharacterReference.fields + ["讀音候選"], id: \.self) { key in
                                Text(ui(key)).tag(key)
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(title(field))
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                }.accessibilityIdentifier("lookupBooks")
                Spacer()
                if isBook { CharacterRangeButton() }
            }.padding(.horizontal)
            if field == "讀音候選" {
                SingleLanguageSelectionPanel(tables: model.installed?.tables ?? [], language: $language,
                    state: selector, entryID: "inputReadingLanguage").padding(.horizontal)
            }
            if busy { ProgressView() }
            if let failure { Text(failure).foregroundStyle(.secondary) }
            if isBook && !books.characters.isEmpty { bookResults }
            else if !isBook { candidates }
            else { Spacer() }
        }
        .appPageStyle().navigationTitle(ui("辭典查詢")).navigationBarTitleDisplayMode(.inline)
        .onChange(of: field) { _, _ in clear(); if isBook { search() } }
        .onChange(of: characterRange) { _, _ in clear(); search() }
        .onChange(of: language) { _, _ in clear() }
        .onChange(of: input) { _, _ in clear() }
        .onDisappear { task?.cancel(); busy = false }
    }

    private var bookResults: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack {
                    ForEach(books.characters, id: \.self) { hz in
                        Button { active = hz } label: { GlyphChoiceText(hz) }
                            .buttonStyle(.bordered).tint(active == hz ? AppAccent.color : .gray)
                            .accessibilityIdentifier("lookupCandidate-" + hz)
                    }
                    if more { Button(ui("載入更多（每次 100 筆）")) { search(append: true) }.disabled(busy) }
                }.padding(.horizontal)
            }.fixedSize(horizontal: false, vertical: true)
            if !active.isEmpty {
                LookupReadings(character: active, entries: books.entries[active] ?? []) {
                    dismiss()
                    choose(active, nil)
                }
            }
        }
    }

    private var candidates: some View {
        List {
            ForEach(hits.indices, id: \.self) { i in
                let hit = hits[i]
                let hz = hit["hz"] ?? "", value = hit["value"] ?? ""
                HStack {
                    Button {
                        dismiss()
                        choose(field == "讀音候選" ? value : hz, field == "讀音候選" ? language : nil)
                    } label: {
                        HStack {
                            Text(hz).font(.title2.bold()).foregroundStyle(AppAccent.color)
                            Text(value).foregroundStyle(.primary)
                        }
                    }.buttonStyle(.borderless).accessibilityIdentifier("lookupCandidate-" + hz)
                    if field == "讀音候選" {
                        IPAPlayButton(request: IPARequest(value, table: model.table(named: language)))
                    }
                }
            }
            if more { Button(ui("載入更多（每次 100 筆）")) { search(append: true) }.disabled(busy) }
        }.listStyle(.plain)
    }
    private func clear() {
        task?.cancel()
        generation += 1
        hits = []; books = LookupBookPages(); active = ""
        more = false; busy = false; failure = nil
    }
    private func search(append: Bool = false) {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !query.isEmpty, field != "讀音候選" || !language.isEmpty else { return }
        if !append { focused = false; clear() }
        let request = generation, offset = isBook ? books.count : hits.count, source = field, point = language
        failure = nil
        busy = true
        task = Task {
            do {
                let rows: [[String: String]]
                if source == "讀音候選" {
                    let range = CharacterSearchRange(rawValue: characterRange) ?? .all
                    rows = try await Self.readingCandidates(query, point: point, range: range, repository: model.repository)
                } else {
                    let range = CharacterSearchRange(rawValue: characterRange) ?? .all
                    let allowed = range == .all ? nil : try await CharacterRangeIndex.shared.allowed(range)
                    rows = try await CharacterReferenceIndex.shared.reverseLookup(field: source, input: query, offset: offset, allowed: allowed)
                }
                guard request == generation, !Task.isCancelled else { return }
                more = source != "讀音候選" && rows.count > 100
                let page = rows.prefix(more ? 100 : rows.count)
                if isBook {
                    books.append(page)
                    if active.isEmpty { active = books.characters.first ?? "" }
                } else {
                    hits.append(contentsOf: page)
                }
                if offset == 0 && rows.isEmpty { failure = ui("沒有結果") }
            } catch { if request == generation && !Task.isCancelled { failure = error.localizedDescription } }
            if request == generation { busy = false }
        }
    }

    nonisolated private static func readingCandidates(_ query: String, point: String, range: CharacterSearchRange,
                                                      repository: DictionaryRepository) async throws -> [[String: String]] {
        try Task.checkCancellation()
        let forms = CharacterVariants.pickerChoices(query)
        let filtered = try await CharacterRangeIndex.shared.filter(forms, range: range)
        let found = try await repository.searchAllCharacters(filtered.joined(), language: point)
        var seen = Set<String>(), rows = [[String: String]]()
        for reading in found {
            try Task.checkCancellation()
            for part in reading.pronunciation.split(separator: "\t") {
                let ipa = String(part)
                if seen.insert(reading.characters + "\u{0}" + ipa).inserted {
                    rows.append(["hz": reading.characters, "value": ipa])
                }
            }
        }
        return rows
    }
}

private struct LookupReadings: View {
    let character: String
    let entries: [[String: String]]
    let open: () -> Void
    @EnvironmentObject private var model: AppModel
    @State private var readings = [Reading]()
    @State private var loaded = ""
    @State private var reference: ReferencePage?

    var body: some View {
        List {
            HStack {
                Text(character).font(.largeTitle.bold())
                Spacer()
                Button(action: open) { Label(ui("字典"), systemImage: "book") }
                    .accessibilityIdentifier("lookupOpen").buttonStyle(.borderless)
            }
            ForEach(entries.indices, id: \.self) { i in
                let entry = entries[i]
                if let book = entry["field"], let value = entry["value"] {
                    VStack(alignment: .leading, spacing: 4) {
                        Button(contentUI(book)) {
                            var data = CharacterReference(character: character)
                            data.values[book] = value
                            reference = ReferencePage(data: data, book: book)
                        }.buttonStyle(.borderless)
                        Text(value).lineLimit(4).textSelection(.enabled)
                    }
                }
            }
            if loaded == character {
                ResultRows(rows: readings) { row in
                    HStack(alignment: .top) {
                        let table = model.table(named: row.language)
                        Button { model.tableDetail = table } label: {
                            LanguageBadge(name: row.language, table: table)
                        }.buttonStyle(.borderless)
                        FavoriteButton(reading: row)
                        VStack(alignment: .leading) {
                            PronunciationView(raw: row.pronunciation, table: table, wrapReadings: true, showsPlayback: true)
                            if !row.displayNote.isEmpty { SystemText(row.displayNote, color: .secondaryLabel) }
                        }
                    }
                }
            } else { ProgressView() }
        }.listStyle(.plain).scrollDismissesKeyboard(.immediately)
        .sheet(item: $reference) { CharacterReferenceDetail(page: $0) }
        .task(id: character) {
            do {
                let found = try await model.repository.searchAllCharacters(character, language: model.language, languages: model.selectedLanguages)
                let tables = model.installed?.tables ?? []
                let rows = await Task.detached(priority: .userInitiated) {
                    ResultOrdering.sorted(found, ranks: ResultOrdering.ranks(tables, namespace: "dictionary"))
                }.value
                guard !Task.isCancelled else { return }
                readings = rows
                loaded = character
            } catch {
                if !Task.isCancelled { loaded = character; readings = []; model.error = error.localizedDescription }
            }
        }
    }
}
