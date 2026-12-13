import SwiftUI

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
        default: return ui(isBook ? "請輸入繁體或簡體正文" : "請輸入編碼")
        }
    }
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField(prompt, text: $input).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().focused($focused).submitLabel(.search)
                    .onSubmit { search() }.accessibilityIdentifier("lookupInput")
                QueryButton { search() }.accessibilityIdentifier("lookupSubmit")
            }.padding(.horizontal)
            HStack {
                Menu {
                    Picker(ui("查詢方式"), selection: $field) {
                        Text(ui("全部辭典")).tag("全部辭典")
                        ForEach(CharacterReference.books, id: \.self) { Text(title($0)).tag($0) }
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
            if isBook && !hits.isEmpty { bookResults }
            else if !isBook { candidates }
            else { Spacer() }
        }
        .appPageStyle().navigationTitle(ui("辭典查詢")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(CharacterReference.fields + ["讀音候選"], id: \.self) { key in
                        Button(ui(key)) { field = key }
                    }
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel(ui("字形與辭典檢索"))
            }
        }
        .onChange(of: field) { _, _ in clear(); if isBook { search() } }
        .onChange(of: characterRange) { _, _ in clear(); search() }
        .onChange(of: language) { _, _ in clear() }
        .onChange(of: input) { _, _ in clear() }
        .onDisappear { task?.cancel(); busy = false }
    }

    private var bookResults: some View {
        var seen = Set<String>()
        let choices = hits.compactMap { $0["hz"] }.filter { seen.insert($0).inserted }
        return VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack {
                    ForEach(choices, id: \.self) { hz in
                        Button { active = hz } label: { GlyphChoiceText(hz) }
                            .buttonStyle(.bordered).tint(active == hz ? AppAccent.color : .gray)
                            .accessibilityIdentifier("lookupCandidate-" + hz)
                    }
                    if more { Button(ui("載入更多（每次 100 筆）")) { search(append: true) }.disabled(busy) }
                }.padding(.horizontal)
            }.fixedSize(horizontal: false, vertical: true)
            if !active.isEmpty {
                LookupReadings(character: active, entries: hits.filter { $0["hz"] == active }) {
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
                Button {
                    dismiss()
                    choose(field == "讀音候選" ? value : hz, field == "讀音候選" ? language : nil)
                } label: {
                    HStack {
                        Text(hz).font(.title2.bold()).foregroundStyle(AppAccent.color)
                        Text(value).foregroundStyle(.primary)
                    }
                }.accessibilityIdentifier("lookupCandidate-" + hz)
            }
            if more { Button(ui("載入更多（每次 100 筆）")) { search(append: true) }.disabled(busy) }
        }.listStyle(.plain)
    }
    private func clear() {
        task?.cancel()
        generation += 1; hits = []; active = ""; more = false; busy = false; failure = nil
    }
    private func search(append: Bool = false) {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !query.isEmpty, field != "讀音候選" || !language.isEmpty else { return }
        if !append { focused = false; clear() }
        let request = generation, offset = hits.count, source = field, point = language
        busy = true
        task = Task {
            do {
                let rows: [[String: String]]
                if source == "讀音候選" {
                    let forms = CharacterVariants.pickerChoices(query)
                    let range = CharacterSearchRange(rawValue: UserDefaults.standard.string(forKey: CharacterSearchRange.preferenceKey) ?? "") ?? .all
                    let filtered = try await CharacterRangeIndex.shared.filter(forms, range: range)
                    let found = try await model.repository.searchAllCharacters(filtered.joined(), language: point)
                    var seen = Set<String>()
                    rows = found.flatMap { reading in
                        reading.pronunciation.components(separatedBy: "\t").compactMap { ipa in
                            guard !ipa.isEmpty, seen.insert(reading.characters + "\u{0}" + ipa).inserted else { return nil }
                            return ["hz": reading.characters, "value": ipa]
                        } as [[String: String]]
                    }
                } else {
                    let range = CharacterSearchRange(rawValue: characterRange) ?? .all
                    let allowed = range == .all ? nil : try await CharacterRangeIndex.shared.allowed(range)
                    rows = try await CharacterReferenceIndex.shared.reverseLookup(field: source, input: query, offset: offset, allowed: allowed)
                }
                guard request == generation, !Task.isCancelled else { return }
                more = source != "讀音候選" && rows.count > 100
                hits.append(contentsOf: more ? Array(rows.prefix(100)) : rows)
                if active.isEmpty { active = hits.first?["hz"] ?? "" }
                if hits.isEmpty { failure = ui("沒有結果") }
            } catch { if request == generation && !Task.isCancelled { failure = error.localizedDescription } }
            if request == generation { busy = false }
        }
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
                            PronunciationView(raw: row.pronunciation, table: table, wrapReadings: true)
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
