import SwiftUI

struct ResultArrangementSettings: View {
    @AppStorage("resultArrangement") private var selection = "list"
    @Environment(\.dismiss) private var dismiss
    static let choices = [("list", "呈列排列"), ("horizontal", "呈橫向表格排列"), ("vertical", "呈縱向表格排列"), ("initial", "按聲母排列"), ("final", "按韻母排列")]
    var body: some View {
        NavigationStack {
            Form {
                ForEach(Self.choices, id: \.0) { value, title in
                    Button { selection = value } label: {
                        HStack { Text(ui(title)).foregroundStyle(.primary); Spacer(); if selection == value { Image(systemName: "checkmark") } }
                            .contentShape(Rectangle())
                    }.accessibilityIdentifier("arrangement-" + value)
                }
            }.appPageStyle().navigationTitle(ui("排列")).toolbar { Button(ui("完成")) { dismiss() } }
        }
    }
}

struct ResultTableIndex {
    var languages = [String]()
    var characters = [String]()
    var cells = [String: [String: [Reading]]]()
    init(_ readings: [Reading]) {
        var chars = Set<String>()
        append(readings[...], seen: &chars)
    }

    // Structured work stops with the view when another query supersedes it.
    static func prepare(_ readings: [Reading]) async -> Self? {
        var index = Self([]), chars = Set<String>()
        for start in stride(from: 0, to: readings.count, by: 512) {
            guard !Task.isCancelled else { return nil }
            index.append(readings[start...].prefix(512), seen: &chars)
        }
        return index
    }

    private mutating func append(_ readings: ArraySlice<Reading>, seen chars: inout Set<String>) {
        for row in readings {
            if !row.characters.isEmpty && !row.characters.contains(where: { $0.isWhitespace }) {
                insert(row, character: row.characters, seen: &chars)
            } else {
                var distinct = Set<String>()
                for part in row.characters.split(whereSeparator: { $0.isWhitespace }) {
                    let character = String(part)
                    if distinct.insert(character).inserted { insert(row, character: character, seen: &chars) }
                }
            }
        }
    }

    private mutating func insert(_ row: Reading, character: String, seen: inout Set<String>) {
        if cells[row.language] == nil { languages.append(row.language) }
        if seen.insert(character).inserted { characters.append(character) }
        cells[row.language, default: [:]][character, default: []].append(row)
    }
}

extension ResultTableIndex {
    func visibleLanguages(for selected: Set<String>) -> [String] {
        guard !selected.isEmpty else { return [] }
        return languages.filter { language in
            guard let row = cells[language] else { return false }
            if selected.count < row.count { return selected.contains { row[$0] != nil } }
            return row.keys.contains(where: selected.contains)
        }
    }

    func tsv(characters visible: [String], languagesAsRows: Bool, includeNotes: Bool,
             format: (Reading) -> String) -> String {
        let langs = visibleLanguages(for: Set(visible))
        let columns = languagesAsRows ? visible : langs
        let rows = languagesAsRows ? langs : visible
        func clean(_ text: String) -> String { text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
        var lines = [([ui(languagesAsRows ? "語言" : "漢字")] + columns.map(clean)).joined(separator: "\t")]
        for row in rows {
            let values = columns.map { column -> String in
                let matches = cells[languagesAsRows ? row : column]?[languagesAsRows ? column : row] ?? []
                return matches.map { reading in
                    [clean(format(reading)), includeNotes ? clean(reading.displayNote) : ""]
                        .filter { !$0.isEmpty }.joined(separator: " ")
                }.joined(separator: " / ")
            }
            lines.append(([clean(row)] + values).joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }
}

struct DictionaryResultTable: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject private var selector: LanguageSelectionState
    @AppStorage("uniqueSchemeRows") private var unique = false
    let languagesAsRows: Bool
    var viewportHeight: CGFloat = 500
    var onFilter: (Int, [String]?) -> Void = { _, _ in }
    @State private var excluded = Set<String>()
    @State private var includeNotes = false
    @State private var exporting = false
    @AppStorage("toneStyle") private var toneStyle = "baSheng"
    @AppStorage("pitchStyle") private var pitchStyle = "curve"
    @State private var inspected: String?
    @State private var prepared: ResultTableIndex?
    @State private var revision = -1
    var body: some View {
        VStack(alignment: .leading) {
            if let index = prepared, revision == model.resultRevision {
                table(tableIndex(index))
            } else { ProgressView() }
        }.task(id: model.resultRevision) {
            let token = model.resultRevision
            guard token != revision else { return }
            prepared = nil
            guard let index = await model.resultGrid(for: token),
                  !Task.isCancelled, token == model.resultRevision else { return }
            prepared = index
            excluded = []
            revision = token
        }
    }

    private func table(_ index: ResultTableIndex) -> some View {
        VStack(alignment: .leading) {
            HStack {
                characterSelection(index.characters)
                Menu {
                    Toggle(ui("包含註釋"), isOn: $includeNotes)
                    Button(ui("複製 TSV")) { UIPasteboard.general.string = tsv(index) }
                    Button(ui("匯出 TSV")) { exporting = true }
                } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel(ui("匯出 TSV")).disabled(index.characters.allSatisfy(excluded.contains))
            }
            grid(index)
        }.onChange(of: index.characters) { _, _ in excluded = [] }
            .exportShareSheet(isPresented: $exporting, filename: "MCPDict.tsv", data: { Data(tsv(index).utf8) },
                              onError: { model.error = $0.localizedDescription })
            .sheet(isPresented: Binding(get: { inspected != nil }, set: { if !$0 { inspected = nil } })) {
                if let char = inspected {
                    NavigationStack {
                        List {
                            AnalysisCharacterRow(character: char)
                            Button(ui("在地圖上顯示"), systemImage: "map") {
                                inspected = nil
                                model.openResultOnMap(char)
                            }
                        }.appPageStyle()
                            .toolbar { Button(ui("完成")) { inspected = nil } }
                    }
                }
            }
    }
    private func characterSelection(_ characters: [String]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack {
                ForEach(characters, id: \.self) { character in
                    Button { if !excluded.insert(character).inserted { excluded.remove(character) } } label: {
                        Label(character, systemImage: excluded.contains(character) ? "square" : "checkmark.square.fill")
                    }.buttonStyle(.borderless)
                }
            }
        }
    }
    private func tableIndex(_ original: ResultTableIndex) -> ResultTableIndex {
        var index = original
        if selector.kind == .custom {
            index.languages = selector.custom.inDisplayOrder(index.languages, language: { $0 }, unique: unique)
        }
        return index
    }
    private func tsv(_ index: ResultTableIndex) -> String {
        index.tsv(characters: index.characters.filter { !excluded.contains($0) }, languagesAsRows: languagesAsRows,
                  includeNotes: includeNotes) { row in
            row.pronunciation.components(separatedBy: "\t").map {
                ToneDisplay.text($0, table: model.table(named: row.language), style: toneStyle, pitch: pitchStyle)
            }.joined(separator: " / ")
        }
    }
    private func grid(_ index: ResultTableIndex) -> some View {
        let characters = excluded.isEmpty ? index.characters : index.characters.filter { !excluded.contains($0) }
        let languages = excluded.isEmpty ? index.languages : index.visibleLanguages(for: Set(characters))
        let rows = languagesAsRows ? languages : characters
        let columns = languagesAsRows ? characters : languages
        // LazyHStack can report the height of only its first cell. Measure
        // every visible cell together, including multiline selectable notes.
        // Pad skipped columns to keep horizontal scrolling cheap and stable.
        return GridViewport(columnCount: columns.count) { window in
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        Text("").frame(width: 150)
                        ForEach(window, id: \.self) { i in
                            header(columns[i], language: !languagesAsRows).frame(width: 180).padding(8)
                        }
                    }.padding(.leading, CGFloat(window.lowerBound) * 196)
                        .background(Color(uiColor: AppTheme.inset))
                    ForEach(rows.indices, id: \.self) { i in
                        let row = rows[i]
                        HStack(alignment: .top, spacing: 0) {
                            header(row, language: languagesAsRows).frame(width: 134).padding(8)
                            Color.clear.frame(width: CGFloat(window.lowerBound) * 196, height: 0)
                            ForEach(window, id: \.self) { j in
                                let column = columns[j]
                                cell(index, language: languagesAsRows ? row : column, character: languagesAsRows ? column : row)
                            }
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                }
        }
        .id(languagesAsRows)
        .onChange(of: excluded, initial: true) { _, _ in
            onFilter(revision, excluded.isEmpty ? nil : languages)
        }
        .frame(height: max(240, viewportHeight * 0.65)).accessibilityIdentifier("dictionary-result-table")
    }

    static func columnWindow(first: Int, width: CGFloat, count: Int) -> Range<Int> {
        if count <= 10 { return 0..<count }
        let visible = max(1, Int(ceil(width / 196)) + 1)
        let start = min(max(0, first), max(0, count - visible))
        return max(0, start - 3)..<min(count, start + visible + 3)
    }

    private func cell(_ index: ResultTableIndex, language: String, character: String) -> some View {
        let readings = index.cells[language]?[character] ?? []
        return VStack(alignment: .leading, spacing: 6) {
            if readings.isEmpty { Text("—").foregroundStyle(.secondary) }
            ForEach(readings, id: \.self) { reading in
                HStack(alignment: .top) {
                    DictionaryReadingActions(reading: reading, cellCharacter: character)
                    FavoriteButton(reading: reading)
                    PronunciationView(raw: reading.pronunciation, table: model.table(named: language), wrapReadings: true, showsPlayback: true,
                                      matching: model.resultMode == .pronunciation ? model.resultQuery : nil)
                }
                if !reading.displayNote.isEmpty { SystemText(reading.displayNote, color: .secondaryLabel)
                        .fixedSize(horizontal: false, vertical: true) }
            }
        }.frame(width: 180, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(8)
    }
    @ViewBuilder private func header(_ value: String, language: Bool) -> some View {
        if language {
            Button { model.tableDetail = model.table(named: value) } label: { LanguageBadge(name: value, table: model.table(named: value)) }.buttonStyle(.plain)
        } else { Button { inspected = value } label: { Text(value).font(.title3) }.buttonStyle(.borderless) }
    }
}

// Keep scrolling state local. Moving one column must not re-filter thousands
// of language rows or redo custom scheme ordering. Each step is covered by
// the three extra columns measured on both sides of the visible cells.
private struct GridViewport<Content: View>: View {
    let columnCount: Int
    @ViewBuilder let content: (Range<Int>) -> Content
    @State private var firstColumn = 0
    @Namespace private var gridSpace

    var body: some View {
        GeometryReader { viewport in
            let window = DictionaryResultTable.columnWindow(first: firstColumn, width: viewport.size.width, count: columnCount)
            ScrollView([.horizontal, .vertical]) {
                content(window)
                    .frame(width: 150 + CGFloat(columnCount) * 196, alignment: .leading)
                    .onGeometryChange(for: Int.self) { geometry in
                        guard columnCount > 10 else { return 0 }
                        let offset = -geometry.frame(in: .named(gridSpace)).minX - 150
                        return max(0, Int(offset / 196)) / 3 * 3
                    } action: { firstColumn = $0 }
            }.coordinateSpace(name: gridSpace)
        }
    }
}
