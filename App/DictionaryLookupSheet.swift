import SwiftUI

struct DictionaryLookupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @StateObject private var selector = LanguageSelectionState(namespace: "dictionaryInput")
    @State private var input: String
    @State private var field = "全部辭典"
    @State private var language = ""
    @State private var charactersOnly = false
    @State private var hits = [[String: String]]()
    @State private var more = false
    @State private var busy = false
    @State private var failure: String?
    @State private var generation = 0
    private let choose: (String, String?) -> Void

    init(initial: String, choose: @escaping (String, String?) -> Void) {
        _input = State(initialValue: initial)
        self.choose = choose
    }
    var body: some View {
        NavigationStack {
            List {
                Picker(ui("查詢方式"), selection: $field) {
                    ForEach(["全部辭典"] + CharacterReference.books + CharacterReference.fields + ["讀音候選"], id: \.self) {
                        Text(CharacterReference.books.contains($0) ? contentUI($0) : ui($0)).tag($0)
                    }
                }
                if field == "讀音候選" {
                    SingleLanguageSelectionPanel(tables: model.installed?.tables ?? [], language: $language,
                        state: selector, entryID: "inputReadingLanguage")
                }
                HStack {
                    TextField(ui("查詢"), text: $input).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().onSubmit { search() }.accessibilityIdentifier("lookupInput")
                    Button(ui("查詢")) { search() }.accessibilityIdentifier("lookupSubmit")
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (field == "讀音候選" && language.isEmpty))
                }
                if field != "讀音候選" { Toggle(ui("僅漢字"), isOn: $charactersOnly) }
                if busy { ProgressView() }
                if let failure { Text(failure).foregroundStyle(.secondary) }
                ForEach(hits.indices, id: \.self) { i in
                    let hit = hits[i]
                    let hz = hit["hz"] ?? "", value = hit["value"] ?? ""
                    Button {
                        dismiss()
                        choose(field == "讀音候選" ? value : hz, field == "讀音候選" ? language : nil)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(hz).font(.headline)
                            if !charactersOnly || field == "讀音候選" {
                                Text((field == "全部辭典" ? contentUI(hit["field"] ?? "") + " · " : "") + value)
                                    .foregroundStyle(.secondary).lineLimit(4)
                            }
                        }
                    }.accessibilityIdentifier("lookupCandidate-" + hz)
                }
                if more { Button(ui("載入更多（每次 100 筆）")) { search(append: true) }.disabled(busy) }
            }
            .appPageStyle().navigationTitle(ui("字形與辭典檢索")).navigationBarTitleDisplayMode(.inline)
            .onChange(of: field) { _, _ in clear() }
            .onChange(of: language) { _, _ in clear() }
            .onChange(of: input) { _, _ in clear() }
            .onDisappear { clear() }
            .toolbar { Button(ui("完成")) { dismiss() } }
        }
    }
    private func clear() { generation += 1; hits = []; more = false; busy = false; failure = nil }
    private func search(append: Bool = false) {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !query.isEmpty, field != "讀音候選" || !language.isEmpty else { return }
        if !append { clear() }
        let request = generation, offset = hits.count, source = field, point = language
        busy = true
        Task {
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
                    rows = try await CharacterReferenceIndex.shared.reverseLookup(field: source, input: query, offset: offset)
                }
                guard request == generation else { return }
                more = source != "讀音候選" && rows.count > 100
                hits.append(contentsOf: more ? Array(rows.prefix(100)) : rows)
                if hits.isEmpty { failure = ui("沒有結果") }
            } catch { if request == generation { failure = error.localizedDescription } }
            if request == generation { busy = false }
        }
    }
}
