import SwiftUI

struct CharacterReference {
    static let books = ["說文", "集韻", "康熙", "匯纂", "漢大"]
    static let fields = ["異體字", "字形變體", "字形描述", "部件檢索", "兩分", "總筆畫數", "部首餘筆", "五筆畫", "五筆86", "五筆98", "五筆06", "倉頡三代", "倉頡五代", "倉頡六代", "山人"]
    let character: String
    var block = ""
    var values = [String: String]()
    var code: String { character.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: " ") }
}

actor CharacterReferenceIndex {
    static let shared = CharacterReferenceIndex()
    private var db: SQLiteConnection?
    private static let radicalForms: [String: String] = {
        guard let url = Bundle.main.url(forResource: "RadicalForms", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }()
    func guessCharacter(level: Int) throws -> String {
        guard let url = Bundle.main.url(forResource: "guess-characters", withExtension: "json", subdirectory: "BundledTables") else {
            throw DictionaryFailure(message: "缺少猜字資料")
        }
        let all = try JSONDecoder().decode([String].self, from: Data(contentsOf: url))
        let left = level == 0 ? 2 : max(1, (level - 1) * 2000)
        let right = level == 0 ? 6000 : level * 2000
        guard all.count >= right, let character = Array(all[left..<right]).randomElement() else {
            throw DictionaryFailure(message: "缺少猜字資料")
        }
        return character
    }
    func reverseLookup(field: String, input: String, offset: Int, allowed: Set<String>? = nil) throws -> [[String: String]] {
        let books = CharacterReference.books
        let words = input.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty, field == "全部辭典" || (books + CharacterReference.fields).contains(field) else { return [] }
        let connection = try referenceDatabase()
        connection.enableCancellation()
        let fields = field == "全部辭典" ? books : [field]
        var bindings = fields
        var conditions = ["field IN (" + fields.map { _ in "?" }.joined(separator: ",") + ")"]
        if books.contains(field) || field == "全部辭典" {
            for word in words {
                let forms = Set([word, word.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? word,
                                 word.applyingTransform(StringTransform("Traditional-Simplified"), reverse: true) ?? word])
                conditions.append("(" + forms.map { _ in "instr(value, ?) > 0" }.joined(separator: " OR ") + ")")
                bindings += forms
            }
        } else if ["字形描述", "部件檢索"].contains(field) {
            let components = Set(words.joined().unicodeScalars.map { Self.radicalForms[String($0)] ?? String($0) })
            conditions.append("NOT EXISTS (SELECT 1 FROM json_each(?) part WHERE instr(entries.value, part.value) = 0)")
            bindings.append(String(decoding: try JSONEncoder().encode(components), as: UTF8.self))
        } else {
            let prefix = field.hasPrefix("倉頡") || (field.hasPrefix("五筆") && field != "五筆畫") || field == "山人"
            let values = words
            conditions.append("(" + values.map { _ in
                return prefix ? "instr(' ' || lower(value), ?) > 0" : "instr(' ' || lower(value) || ' ', ?) > 0"
            }.joined(separator: " OR ") + ")")
            bindings += values.map { value in
                let key = field == "部首餘筆" ? value.replacingOccurrences(of: "-", with: "f") : value
                return " " + key.lowercased() + (prefix ? "" : " ")
            }
        }
        if let allowed {
            conditions.append("hz IN (SELECT value FROM json_each(?))")
            bindings.append(String(decoding: try JSONEncoder().encode(allowed), as: UTF8.self))
        }
        return try connection.rows("SELECT hz, field, value FROM entries WHERE " + conditions.joined(separator: " AND ")
            + " ORDER BY hz,field LIMIT 101 OFFSET ?", bindings + [String(offset)])
    }

    private func referenceDatabase() throws -> SQLiteConnection {
        if let db { return db }
        guard let url = Bundle.main.url(forResource: "references", withExtension: "db", subdirectory: "BundledTables")
        else { throw DictionaryFailure(message: ui("缺少漢字範圍資料")) }
        let connection = try SQLiteConnection(url: url)
        db = connection
        return connection
    }

    func lookup(_ character: String) throws -> CharacterReference {
        let db = try referenceDatabase()
        var result = CharacterReference(character: character)
        if let scalar = character.unicodeScalars.first {
            result.block = try db.rows("SELECT label FROM ranges WHERE ? BETWEEN lo AND hi", [String(scalar.value)]).first?["label"] ?? ""
        }
        for row in try db.rows("SELECT field,value FROM entries WHERE hz=?", [character]) {
            if let field = row["field"], let value = row["value"] { result.values[field] = value }
        }
        return result
    }
}

struct ReferencePage: Identifiable {
    let data: CharacterReference
    let book: String?
    var id: String { data.character + (book ?? "Unicode") }
}

struct CharacterReferenceHeader: View {
    let character: String
    let show: (ReferencePage) -> Void
    let map: () -> Void
    @State private var loaded: CharacterReference?
    @State private var moreInformation = false
    @AppStorage(ReferencePreferences.key) private var raw = ""
    @EnvironmentObject var model: AppModel
    var body: some View {
        let data = loaded?.character == character ? loaded! : CharacterReference(character: character)
        let settings = ReferencePreferences.load(raw)
        VStack(alignment: .leading, spacing: 6) {
            Group {
                let expanded = settings.fieldOrder.filter { settings.mode($0) == "expanded" && settings.value($0, data: data) != nil }
                let collapsed = settings.fieldOrder.filter { settings.mode($0) == "collapsed" && settings.value($0, data: data) != nil }
                WrappingInformationLayout {
                        ForEach(expanded, id: \.self) { field in
                            SystemText(settings.value(field, data: data) ?? "", color: .label)
                                .accessibilityIdentifier(field == "Unicode" ? "characterUnicode" : "characterInfo-" + field)
                        }
                        if !collapsed.isEmpty {
                            Button { moreInformation = true } label: { Text("⋯") }
                                .accessibilityLabel(ui("更多字形資料"))
                                .popover(isPresented: $moreInformation) {
                                    ScrollView {
                                        VStack(alignment: .leading, spacing: 10) {
                                            ForEach(collapsed, id: \.self) { field in SystemText(settings.value(field, data: data) ?? "") }
                                        }.padding()
                                    }.frame(minWidth: 260, idealHeight: 280).presentationCompactAdaptation(.popover)
                                }
                        }
                }.font(.body)
            }
            HStack {
                SystemText(character, pointSize: 46, serif: true).accessibilityIdentifier("dictionaryHeadword")
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(settings.order.filter { !settings.hidden.contains($0) }, id: \.self) { item in
                            if item == "地圖" {
                                Button(action: map) { Image(systemName: "map") }.accessibilityLabel(ui("在地圖上顯示")).accessibilityIdentifier("characterMap")
                            } else if data.values[item] != nil {
                                Button(contentUI(item)) { show(.init(data: data, book: item)) }
                            }
                        }
                        OnlineDictionaryMenu(character: character)
                    }
                }
            }
        }.buttonStyle(.borderless)
        .task(id: character) {
            do {
                let info = try await CharacterReferenceIndex.shared.lookup(character)
                if !Task.isCancelled { loaded = info }
            } catch { if !Task.isCancelled { model.error = error.localizedDescription } }
        }
    }
}

struct CharacterReferenceDetail: View {
    let page: ReferencePage
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    SystemText(page.data.character, pointSize: 46, serif: true)
                    if let book = page.book { SystemText(page.data.values[book] ?? "") }
                    else {
                        SystemText(page.data.code)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding().textSelection(.enabled)
            }.appPageStyle().navigationTitle(contentUI(page.book ?? "統一碼")).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(ui("完成")) { dismiss() } }
        }
    }
}
