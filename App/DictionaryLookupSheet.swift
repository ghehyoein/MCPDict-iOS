import SwiftUI

struct DictionaryLookupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @StateObject private var selector = LanguageSelectionState(namespace: "dictionaryInput")
    @FocusState private var focused: Bool
    @State private var input: String
    @State private var field = "全部辭典"
    @State private var language = ""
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
        VStack(spacing: 12) {
            HStack {
                TextField(ui("查詢"), text: $input).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().focused($focused).submitLabel(.search)
                    .onSubmit { search() }.accessibilityIdentifier("lookupInput")
                Button(ui("查詢")) { search() }.accessibilityIdentifier("lookupSubmit")
                    .disabled(busy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (field == "讀音候選" && language.isEmpty))
            }.padding(.horizontal).padding(.top, 8)
            VStack(spacing: 8) {
                HStack {
                    Label(ui("查詢方式"), systemImage: "book")
                    Spacer()
                    Picker(ui("查詢方式"), selection: $field) {
                        Text(ui("全部辭典")).tag("全部辭典")
                        Section {
                            ForEach(CharacterReference.books, id: \.self) { Text(contentUI($0)).tag($0) }
                        }
                        Section {
                            ForEach(CharacterReference.fields, id: \.self) { Text(ui($0)).tag($0) }
                        }
                        Text(ui("讀音候選")).tag("讀音候選")
                    }.labelsHidden().pickerStyle(.menu)
                }
                if field == "讀音候選" {
                    SingleLanguageSelectionPanel(tables: model.installed?.tables ?? [], language: $language,
                        state: selector, entryID: "inputReadingLanguage")
                }
            }.padding(12).appPanelBackground(radius: 14).padding(.horizontal)
            if let failure { Text(failure).foregroundStyle(.secondary) }
            if busy { ProgressView() }
            if hits.isEmpty && !busy && failure == nil {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 12)], spacing: 12) {
                        ForEach(CharacterReference.books, id: \.self) { book in
                            Button {
                                field = book
                                focused = true
                            } label: {
                                VStack(spacing: 10) {
                                    Image(systemName: field == book ? "book.fill" : "book.closed")
                                        .font(.title2).foregroundStyle(AppAccent.color)
                                    Text(contentUI(book)).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                                }.frame(maxWidth: .infinity, minHeight: 90).appPanelBackground(radius: 14)
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal)
                }
            } else {
                List {
                    ForEach(hits.indices, id: \.self) { i in
                        let hit = hits[i]
                        let hz = hit["hz"] ?? "", value = hit["value"] ?? ""
                        Button {
                            dismiss()
                            choose(field == "讀音候選" ? value : hz, field == "讀音候選" ? language : nil)
                        } label: {
                            HStack(alignment: .top, spacing: 14) {
                                Text(hz).font(.title.bold()).foregroundStyle(AppAccent.color)
                                    .frame(minWidth: 46, minHeight: 46)
                                    .background(AppAccent.color.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 5) {
                                    if field == "全部辭典" { Text(contentUI(hit["field"] ?? "")).font(.caption).foregroundStyle(.secondary) }
                                    Text(value).lineLimit(5)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("lookupCandidate-" + hz)
                    }
                    if more { Button(ui("載入更多（每次 100 筆）")) { search(append: true) }.disabled(busy) }
                }.listStyle(.plain).scrollDismissesKeyboard(.immediately)
            }
        }
        .appPageStyle().navigationTitle(ui("辭典查詢")).navigationBarTitleDisplayMode(.inline)
        .onChange(of: field) { _, _ in clear() }
        .onChange(of: language) { _, _ in clear() }
        .onChange(of: input) { _, _ in clear() }
        .onDisappear { clear() }
    }
    private func clear() { generation += 1; hits = []; more = false; busy = false; failure = nil }
    private func search(append: Bool = false) {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !query.isEmpty, field != "讀音候選" || !language.isEmpty else { return }
        if !append { focused = false; clear() }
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
