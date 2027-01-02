import SwiftUI

// Match Android WordDB.languageIntro. Character-table metadata may describe a
// different edition, author or file even when the point has the same name.
struct WordProfile {
    static let geography = ["名稱", "地點", "經緯度", "地圖集二分區", "音典分區", "音典過渡分區"]
    static let credits = ["作者", "錄入人", "維護人", "版本", "文件名", "詞表來源", "參考文獻", "補充閲讀",
                          "發音合作人", "詞表修改情況", "詞表品質", "詞表品質說明"]
    let fields: [String: String]
    let file: URL?
    let query: WordQuery
    let fileQuery: WordQuery?

    init(table: TablePackage, archives: [WordTable]) {
        let sources = archives.sorted { $0.source == .mcp && $1.source != .mcp }
        let primary = sources.first
        var values = [String: String]()
        for source in sources {
            for (key, raw) in source.metadata ?? [:] {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if values[key] == nil && !["", "/", "null"].contains(value) { values[key] = value }
            }
        }
        func alias(_ key: String, _ aliases: [String]) {
            if values[key] == nil { values[key] = aliases.compactMap { values[$0] }.first }
        }
        // Resolve aliases within each source first, otherwise an Atlas
        // citation can hide an MCPDict citation stored under an older key.
        func collect(_ keys: [String]) -> String? {
            var seen = Set<String>()
            let parts = sources.compactMap { source in
                keys.compactMap { source.metadata?[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !["", "/", "null"].contains($0) }
            }.filter { seen.insert($0).inserted }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        }
        values["詞表來源"] = collect(["詞表來源", "來源", "字表來源"])
        alias("詞表來源網址", ["來源網址", "字表來源網址"])
        alias("詞表修改情況", ["字表修改情況"])
        alias("詞表品質", ["字表品質"])
        alias("詞表品質說明", ["詞表品質説明", "字表品質説明", "字表品質說明"])
        values["詞表說明"] = collect(["詞表說明", "詞表説明", "词表说明", "說明", "説明", "说明"])
        values["名稱"] = values["語言"] ?? primary?.name ?? table.name
        if values["地點"] == nil {
            let address = ["省", "市", "縣", "鎮", "村", "自然村"].compactMap { values[$0] }.joined()
            if !address.isEmpty { values["地點"] = address }
            else if let primary, primary.metadata == nil { values["地點"] = primary.area }
        }
        if values["經緯度"] == nil, let point = sources.compactMap(\.location).first {
            values["經緯度"] = "\(point.longitude),\(point.latitude)"
        }
        file = Self.link(values["文件名網址"] ?? primary?.file)
        if values["文件名"] == nil { values["文件名"] = file?.lastPathComponent }
        fields = values
        let points = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, table.name) })
        query = WordQuery(tables: [table.name], pointNames: points, sourceOrder: true)
        fileQuery = sources.first(where: { $0.source == .mcp }).map {
            WordQuery(tables: [table.name], pointNames: [$0.id: table.name], sourceOrder: true)
        }
    }
    static func link(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), let scheme = url.scheme,
              ["http", "https"].contains(scheme.lowercased()), url.host != nil else { return nil }
        return url
    }
}

struct WordDetail: View {
    let table: TablePackage
    let directory: WordDirectory
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var library = WordLibrary.shared
    @State private var count: Int?
    @State private var failure: String?

    var body: some View {
        let archives = directory.archives[table.name] ?? []
        let profile = WordProfile(table: table, archives: archives)
        let installed = Set(library.installed.map(\.id))
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(WordProfile.geography, id: \.self) { field($0, profile) }
                    LanguagePointFlagsView(table: table)
                    if let count, count > 0 {
                        SystemText(ui("詞條數") + "：" + String(count), boldPrefix: ui("詞條數") + "：")
                            .accessibilityIdentifier("wordEntryCount")
                    } else if let failure { Text(failure) }
                    else if count == nil { ProgressView() }
                    else { Text(ui("未下載")).foregroundStyle(.secondary) }
                    ForEach(WordProfile.credits, id: \.self) { key in
                        if key == "文件名", let query = profile.fileQuery, let name = profile.fields[key],
                           !installed.isDisjoint(with: query.pointNames.keys) {
                            NavigationLink {
                                CompleteWords(query: query, title: name, source: true, link: profile.file)
                            } label: { Text(ui(key) + "：" + name) }
                        } else { field(key, profile) }
                    }.padding(.top, 2)
                    if let note = profile.fields["詞表說明"] {
                        SystemText(MetadataText.plain(note), detectLinks: true).padding(.top, 10)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .safeAreaInset(edge: .bottom) {
                if let count, count > 0 {
                    NavigationLink(ui("查看完整詞表")) {
                        CompleteWords(query: profile.query, title: table.name)
                    }.accessibilityIdentifier("completeWordList").padding().frame(maxWidth: .infinity).background(.bar)
                }
            }
            .appPageStyle().navigationTitle(table.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(ui("完成")) { dismiss() } }
            .task(id: library.revision) {
                do {
                    let matches = try await WordStore.shared.search(profile.query, limit: 0)
                    if !Task.isCancelled { count = matches.total }
                } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            }
        }
    }

    @ViewBuilder private func field(_ key: String, _ profile: WordProfile) -> some View {
        if let value = profile.fields[key], !value.isEmpty {
            let prefix = ui(key) + "："
            let url = key == "文件名" ? profile.file : WordProfile.link(profile.fields[key + "網址"])
            if let url, value.contains("\n") {
                SystemText(prefix + MetadataText.plain(value), boldPrefix: prefix, detectLinks: true)
                Link(url.absoluteString, destination: url)
            } else {
                SystemText(prefix + MetadataText.plain(value), boldPrefix: prefix, detectLinks: url == nil, linkURL: url)
            }
            forLinks(value)
        }
    }
    private func forLinks(_ value: String) -> some View {
        ForEach(MetadataText.links(value), id: \.absoluteString) { Link($0.absoluteString, destination: $0) }
    }
}

extension WordEntry {
    var tsvLine: String {
        [head, ipa, note, spelling].map { value in
            if !value.contains(where: { $0 == "\t" || $0.isNewline || $0 == "\"" }) { return value }
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }.joined(separator: "\t")
    }
}

struct CompleteWords: View {
    let query: WordQuery
    let title: String
    var source = false
    var link: URL?
    @State private var rows = [WordEntry]()
    @State private var total = 0
    @State private var request = 0
    @ObservedObject private var library = WordLibrary.shared
    @State private var loadedPage: Page?
    private struct Page: Equatable {
        let query: WordQuery
        let tables: [WordTable]
        let request: Int
    }
    private var page: Page {
        // An unrelated download must not reset the reader's position.
        let tables = library.installed.filter { table in
            guard let point = query.pointNames[table.id] else { return false }
            return query.tables?.contains(point) ?? true
        }
        return Page(query: query, tables: tables, request: request)
    }
    @State private var loading = false
    @State private var failure: String?
    @State private var preparingExport = false
    @State private var exporting = false
    @State private var data: Data?

    var body: some View {
        List {
            if source {
                if let link { Link(title, destination: link) }
                SystemText("詞語\t音標\t解釋\t拼音")
            }
            ForEach(rows) { row in
                if source {
                    Text(row.tsvLine).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        SystemText(row.head, weight: .bold)
                        if !row.ipa.isEmpty { SystemText(row.ipa) }
                        if !row.spelling.isEmpty { SystemText(row.spelling, color: .secondaryLabel) }
                        if !row.note.isEmpty { SystemText(row.note) }
                    }
                }
            }
            if let failure { Text(failure) }
            if loading { ProgressView() }
            else if rows.count < total || (rows.isEmpty && failure != nil) {
                Button(ui("載入更多（每次 100 筆）")) { request += 1 }
            }
        }.appPageStyle().navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .task(id: page) {
                let current = page
                guard current != loadedPage else { return }
                if loadedPage?.tables != current.tables || loadedPage?.query != current.query {
                    rows = []
                    total = 0
                }
                // A failed or cancelled fetch must retry the same page, even
                // after repeated taps. Only appended rows advance the cursor.
                guard rows.isEmpty || rows.count < total else { return }
                loading = true
                failure = nil
                defer { if !Task.isCancelled { loading = false } }
                do {
                    let result = try await WordStore.shared.search(query, offset: rows.count, limit: 100,
                                                                   afterID: rows.last?.id)
                    try Task.checkCancellation()
                    guard current == page else { return }
                    if rows.isEmpty { total = result.total }
                    rows += result.entries
                    loadedPage = current
                } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            }
            .toolbar {
                Button {
                    guard !preparingExport else { return }
                    preparingExport = true
                    Task {
                        defer { preparingExport = false }
                        do {
                            data = try await WordStore.shared.exportWords(query)
                            exporting = true
                        } catch { failure = error.localizedDescription }
                    }
                } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel(ui("匯出 TSV"))
            }
            .onChange(of: exporting) { _, showing in if !showing { data = nil } }
            .exportShareSheet(isPresented: $exporting, filename: title.hasSuffix(".tsv") ? title : title + ".tsv",
                              data: { data ?? Data() }, onError: { failure = $0.localizedDescription })
    }
}
