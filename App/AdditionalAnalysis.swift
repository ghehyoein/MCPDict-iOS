import SwiftUI
import UniformTypeIdentifiers

struct CorrespondenceLink: Decodable, Identifiable {
    let left: String
    let right: String
    let chars: [String]
    let stage: Int
    init(left: String, right: String, chars: [String], stage: Int = 0) {
        self.left = left; self.right = right; self.chars = chars; self.stage = stage
    }
    var id: String { String(stage) + "\u{0}" + left + "\u{0}" + right }
}
struct SoundClass: Decodable, Identifiable {
    let value: String
    let names: [String]
    var examples: [String: [String]]? = nil
    var id: String { value }
}

struct AdditionalAnalysisView: View {
    enum Kind: String { case correspondence, soundClasses }
    let kind: Kind
    @EnvironmentObject private var model: AppModel
    @StateObject private var languageSelector = LanguageSelectionState(namespace: "correspondence")
    @State private var languages: Set<String> = {
        let cache = LanguageSelectionCache(), suffix = "." + MapSearchKind.language.rawValue
        return (cache.load("correspondenceLeft" + suffix) ?? []).union(cache.load("correspondenceRight" + suffix) ?? [])
    }()
    @State private var input = ""
    @State private var characters = Set<String>()
    @State private var choices = [String]()
    @State private var mode = "initial"
    @State private var minimumLink = 1
    @State private var minimumNode = 1
    @State private var ignoreMultiple = false
    @State private var links = [CorrespondenceLink]()
    @State private var groups = [SoundClass]()
    @State private var selected = Set<String>()
    @State private var colors = [String: String]()
    @State private var busy = false
    @State private var error: String?
    @State private var map: ToolMapResult?
    @State private var detail: CorrespondenceLink?
    @State private var editingColor: String?
    @State private var exporting = false
    @State private var exportData = Data()
    @State private var savingImage = false
    @State private var exportMessage: String?
    @State private var exportName = "MCPDict-analysis"
    @State private var resultLanguages = [String]()
    @State private var resultMode = ""
    @State private var resultModeKey = ""
    @State private var resultIgnoresMultiple = false
    @State private var resultTables = [TablePackage]()
    @State private var resultCharacters = [String]()
    @State private var hasResult = false
    private var tables: [TablePackage] { model.installed?.tables ?? [] }
    private var title: String { kind == .correspondence ? "多地對應" : "單字音類" }
    private let palette = ["#0072B2", "#D55E00", "#009E73", "#CC79A7", "#E69F00", "#56B4E9"]
    var body: some View {
        List {
            Section {
                if kind == .correspondence {
                    LanguageSelectionPanel(tables: tables, names: $languages, state: languageSelector,
                        entryID: "correspondenceLanguages", inspect: { model.tableDetail = $0 }, languageOnly: true)
                    Stepper("\(ui("連線最少字數"))：\(minimumLink)", value: $minimumLink, in: 1...50)
                    Stepper("\(ui("節點最少字數"))：\(minimumNode)", value: $minimumNode, in: 1...100)
                    Toggle(ui("忽略多音節讀音"), isOn: $ignoreMultiple)
                } else {
                    TextField(ui("漢字"), text: $input).textFieldStyle(.roundedBorder)
                    if !choices.isEmpty {
                        ScrollView(.horizontal) {
                            HStack { ForEach(choices, id: \.self) { char in
                                Button { if !characters.insert(char).inserted { characters.remove(char) } } label: {
                                    Label(char, systemImage: characters.contains(char) ? "checkmark.square.fill" : "square")
                                }.buttonStyle(.borderless)
                            } }
                        }
                    }
                }
                Picker(ui("今音觀察維度"), selection: $mode) {
                    Text(ui("聲母")).tag("initial")
                    Text(ui("韻母")).tag("final")
                    Text(ui("聲調")).tag("tone")
                    Text(ui("忽略聲調")).tag("notone")
                    Text(ui("完整讀音")).tag("full")
                }
                Button(ui(kind == .correspondence ? "生成桑基圖" : "生成對應表")) { Task { await run() } }
                    .accessibilityIdentifier("runAdditionalAnalysis")
                if busy { ProgressView() }
                if let error { SystemText(error).foregroundStyle(.red).accessibilityIdentifier("additionalAnalysisError") }
            }.disabled(busy)
            if hasResult && links.isEmpty && groups.isEmpty { Text(ui("沒有符合條件的結果。")) }
            if !links.isEmpty || !groups.isEmpty {
                Section {
                    Button(ui("匯出對應表"), systemImage: "square.and.arrow.up") { prepareCSV() }
                        .accessibilityIdentifier("exportAdditionalCSV")
                    if !links.isEmpty {
                        Button(ui("匯出桑基圖圖片"), systemImage: "photo") {
                            saveImage()
                        }.disabled(savingImage).accessibilityIdentifier("exportSankeyImage")
                        if savingImage { ProgressView() }
                    }
                }.disabled(busy)
            }
            if !links.isEmpty {
                Section(ui("桑基圖")) { CorrespondenceDiagram(links: links, languages: resultLanguages, tables: resultModeKey == "tone" ? [] : resultTables) { detail = $0 }.accessibilityIdentifier("correspondenceDiagram") }
                Section(ui("對應")) {
                    ForEach(links) { link in
                        VStack(alignment: .leading, spacing: 4) {
                            Button(languagePair(link)) { detail = link }
                                .font(.caption).foregroundStyle(.secondary).buttonStyle(.borderless)
                            HStack(spacing: 4) {
                                Button(link.left) { detail = link }.buttonStyle(.borderless)
                                speaker(link.left, column: link.stage)
                                Text("→")
                                Button(link.right) { detail = link }.buttonStyle(.borderless)
                                speaker(link.right, column: link.stage + 1)
                            }
                            Button("\(ui("字數"))：\(link.chars.count)") { detail = link }
                                .foregroundStyle(.secondary).buttonStyle(.borderless)
                        }
                    }
                }
            }
            if !groups.isEmpty {
                Section {
                    Button(ui("全部")) { selected = Set(groups.map(\.value)) }.buttonStyle(.borderless)
                    ForEach(groups) { group in
                        HStack {
                            Button { if !selected.insert(group.value).inserted { selected.remove(group.value) } } label: {
                                Label {
                                    HStack(spacing: 4) {
                                        Text(group.value)
                                        Text("(\(group.names.count))")
                                    }
                                } icon: { Image(systemName: selected.contains(group.value) ? "checkmark.square.fill" : "square") }
                            }.buttonStyle(.borderless)
                            if resultModeKey != "tone", let name = group.names.first {
                                IPAPlayButton(request: .analyzed(group.value, table: model.table(named: name)))
                            }
                            Spacer()
                            Button {
                                editingColor = group.value
                            } label: { AnalysisColorSwatch(hex: colors[group.value] ?? palette[0]) }
                                .buttonStyle(.borderless).accessibilityLabel(ui("方案顏色")).accessibilityIdentifier("analysisColor-" + group.value)
                        }
                        DisclosureGroup(ui("語言")) {
                            ForEach(group.names, id: \.self) { name in
                                let table = model.table(named: name)
                                let examples = group.examples?[name] ?? []
                                VStack(alignment: .leading) {
                                    Button { model.tableDetail = table } label: {
                                        LanguageBadge(name: name, table: table)
                                    }.buttonStyle(.borderless)
                                    SpokenText(examples.joined(separator: "、"), voice: .analyzed(Self.exampleIPA(examples), table: table))
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(ui("單字音類")); Spacer()
                        Button { openMap() } label: { Image(systemName: "map") }.accessibilityLabel(ui("在地圖上顯示"))
                    }
                }
            }
        }.appPageStyle().navigationTitle(ui(title)).navigationBarTitleDisplayMode(.inline)
            .task(id: input) {
                guard kind == .soundClasses else { return }
                choices = CharacterResults.characters(input).filter { $0.first.map(GuessLogic.isCharacter) ?? false }.prefix(1).flatMap(CharacterVariants.expand)
                characters = Set(choices.prefix(1))
            }
            .sheet(item: $map) { ToolsComparisonMap(points: $0.points, filterableLegend: true, allowsRotation: true, title: title, legend: $0.legend) }
            .sheet(item: $detail) { link in
                NavigationStack {
                    List {
                        SystemText(languagePair(link))
                        if link.stage >= 0 && resultTables.indices.contains(link.stage + 1) {
                            HStack {
                                SpokenText(link.left, voice: resultModeKey == "tone" ? nil : .analyzed(link.left, table: resultTables[link.stage]))
                                Text("→")
                                SpokenText(link.right, voice: resultModeKey == "tone" ? nil : .analyzed(link.right, table: resultTables[link.stage + 1]))
                            }
                            LinkExamples(link: link, tables: Array(resultTables[link.stage...link.stage + 1]),
                                         mode: resultModeKey, ignoreMultiple: resultIgnoresMultiple)
                        }
                    }.appPageStyle().navigationTitle(ui("例字")).toolbar { Button(ui("完成")) { detail = nil } }
                }
            }
            .navigationDestination(item: $editingColor) { key in
                AnalysisColorEditor(initial: colors[key] ?? palette[0]) { colors[key] = $0 }
            }
            .exportShareSheet(isPresented: $exporting, filename: exportName + ".csv", data: { exportData }, onError: { error = $0.localizedDescription })
            .alert(ui("提示"), isPresented: Binding(get: { exportMessage != nil }, set: { if !$0 { exportMessage = nil } })) {
                Button(ui("好")) { exportMessage = nil }
            } message: { Text(exportMessage ?? "") }
    }
    private func saveImage() {
        guard !savingImage else { return }
        savingImage = true
        Task { @MainActor in
            defer { savingImage = false }
            do {
                let data = SankeyImageExport.png(links: links, languages: resultLanguages, mode: resultMode)
                try await PhotoExport.savePNG(data)
                exportMessage = ui("圖片已儲存至相簿")
            } catch { exportMessage = error.localizedDescription }
        }
    }
    private func languagePair(_ link: CorrespondenceLink) -> String {
        guard resultLanguages.indices.contains(link.stage), resultLanguages.indices.contains(link.stage + 1) else { return "" }
        return resultLanguages[link.stage] + " → " + resultLanguages[link.stage + 1]
    }
    private func prepareCSV() {
        let csv: String
        if kind == .correspondence {
            csv = AnalysisCSV.correspondences(links, languages: resultLanguages, mode: resultMode)
        } else {
            csv = AnalysisCSV.soundClasses(groups.filter { selected.contains($0.value) }, characters: resultCharacters, mode: resultMode, colors: colors)
        }
        exportData = Data(csv.utf8)
        exportName = "MCPDict-" + kind.rawValue; exporting = true
    }
    private func run() async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            // Preserve catalog order in both the diagram and its exports.
            var seen = Set<String>()
            let chosenTables = tables.filter { languages.contains($0.name) && seen.insert($0.name).inserted }
            let chosenNames = chosenTables.map(\.name)
            if kind == .correspondence && chosenNames.count < 2 { throw DictionaryFailure(message: ui("請至少選擇兩個語言點。")) }
            if kind == .soundClasses && characters.isEmpty { throw DictionaryFailure(message: ui("請輸入漢字。")) }
            func analyze(_ rows: [Reading], tables: [TablePackage], names: [String]) async throws -> Data {
                let payload: [String: Any] = ["kind": kind.rawValue, "languages": names, "characters": characters.sorted(),
                    "mode": mode, "minimumLink": minimumLink, "minimumNode": minimumNode, "ignoreMultiple": ignoreMultiple,
                    "dialects": tables.map { ["label": $0.name, "toneConfig": $0.metadata?["聲調"] ?? "", "formatKey": ReadingFormatEngine.key(for: $0.name) ?? ""] },
                    "rows": rows.map { ["language": $0.language, "characters": $0.characters, "reading": $0.pronunciation] }]
                return try await NativeAnalysisEngine.run(JSONSerialization.data(withJSONObject: payload))
            }
            if kind == .correspondence {
                // Keep only two raw tables in memory, irrespective of selection
                // size. Reuse the right table on the next edge, reading it once.
                var previous = try await model.repository.toolLanguageRows(chosenNames[0])
                var computed = [CorrespondenceLink]()
                for stage in 0..<(chosenNames.count - 1) {
                    let next = try await model.repository.toolLanguageRows(chosenNames[stage + 1])
                    let data = try await analyze(previous + next, tables: Array(chosenTables[stage...stage + 1]), names: Array(chosenNames[stage...stage + 1]))
                    let pair = try JSONDecoder().decode([CorrespondenceLink].self, from: data)
                    computed.append(contentsOf: pair.map { CorrespondenceLink(left: $0.left, right: $0.right, chars: $0.chars, stage: stage) })
                    previous = next
                }
                links = computed
            } else {
                let rows = try await model.repository.searchAllCharacters(characters.sorted().joined(), language: "")
                let result = try await analyze(rows, tables: tables, names: [])
                groups = try JSONDecoder().decode([SoundClass].self, from: result)
                selected = Set(groups.map(\.value))
                for (i, group) in groups.enumerated() where colors[group.value] == nil { colors[group.value] = palette[i % palette.count] }
            }
            resultTables = chosenTables
            resultModeKey = mode
            resultIgnoresMultiple = ignoreMultiple
            resultLanguages = chosenTables.map(\.fullName)
            resultMode = ui(["initial":"聲母", "final":"韻母", "tone":"聲調", "notone":"忽略聲調", "full":"完整讀音"][mode] ?? mode)
            resultCharacters = characters.sorted()
            hasResult = true
        } catch { self.error = error.localizedDescription }
    }
    @ViewBuilder private func speaker(_ value: String, column: Int) -> some View {
        if resultTables.indices.contains(column), resultModeKey != "tone" {
            IPAPlayButton(request: .analyzed(value, table: resultTables[column]))
        }
    }
    private static func exampleIPA(_ examples: [String]) -> String {
        examples.map { String($0.drop(while: { $0 != "/" }).dropFirst().dropLast()) }.joined(separator: "、")
    }
    private func openMap() {
        var byName = [String: [SoundClass]]()
        for group in groups where selected.contains(group.value) { for name in group.names { byName[name, default: []].append(group) } }
        let points = byName.keys.sorted().compactMap { name -> DialectPoint? in
            guard let table = model.table(named: name), let location = table.location, location.valid else { return nil }
            let values = byName[name] ?? []
            return DialectPoint(id: name, name: table.fullName, longitude: location.longitude, latitude: location.latitude,
                color: values.map { colors[$0.value] ?? palette[0] }.joined(separator: ","), reading: values.map(\.value).joined(separator: " / "),
                voice: resultModeKey == "tone" ? nil : .analyzed(values.map(\.value).joined(separator: " / "), table: table),
                detailVoice: .analyzed(values.map { Self.exampleIPA($0.examples?[name] ?? []) }.joined(separator: "\n"), table: table),
                copyText: values.compactMap { $0.examples?[name]?.joined(separator: "、") }.joined(separator: "\n"))
        }
        if points.isEmpty { error = ui("當前結果沒有可用的地圖座標。") }
        else { map = ToolMapResult(points: points, legend: groups.filter { selected.contains($0.value) }.map { AnalysisLegend(title: $0.value, color: colors[$0.value] ?? palette[0], names: Set($0.names)) }) }
    }
}

private struct LinkExamples: View {
    let link: CorrespondenceLink
    let tables: [TablePackage]
    let mode: String
    let ignoreMultiple: Bool
    @EnvironmentObject private var model: AppModel
    @State private var readings = [String: [String]]()
    @State private var error: String?

    var body: some View {
        Group {
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(link.chars, id: \.self) { char in
                NavigationLink {
                    ScrollView { AnalysisCharacterRow(character: char).padding() }
                } label: {
                    VStack(alignment: .leading) {
                        Text(char).font(.headline)
                        if let values = readings[char] {
                            ForEach(tables.indices, id: \.self) { i in
                                SpokenText(tables[i].fullName + "  " + values[i], voice: .analyzed(values[i], table: tables[i]))
                            }
                        }
                    }
                }
            }
        }.task(id: link.id) {
            do {
                // Keep the common all-links case compact. Load full readings only for the opened link.
                let languages = tables.map(\.name)
                var examples = [String: [String]]()
                for start in stride(from: 0, to: link.chars.count, by: 64) {
                    try Task.checkCancellation()
                    let batch = link.chars[start..<min(start + 64, link.chars.count)].joined()
                    let rows = try await model.repository.searchAllCharacters(batch, language: "", languages: languages)
                    let input: [String: Any] = ["kind":"linkExamples", "mode":mode, "ignoreMultiple":ignoreMultiple,
                        "values":[link.left, link.right], "dialects":tables.map {
                            ["label":$0.name, "formatKey":ReadingFormatEngine.key(for: $0.name) ?? "", "toneConfig":$0.metadata?["聲調"] ?? ""]
                        }, "rows":rows.map { ["language":$0.language, "characters":$0.characters, "reading":$0.pronunciation] }]
                    let data = try await NativeAnalysisEngine.run(JSONSerialization.data(withJSONObject: input))
                    let match = try JSONDecoder().decode([String: [String]].self, from: data)
                    for char in batch.map(String.init) { examples[char] = match[char] }
                }
                if !Task.isCancelled { readings = examples }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

struct AnalysisCharacterRow: View {
    let character: String
    @State private var page: ReferencePage?
    @State private var map: ToolMapResult?
    @EnvironmentObject private var model: AppModel
    var body: some View {
        CharacterReferenceHeader(character: character, show: { page = $0 }, map: {
            Task {
                do {
                    let rows = try await model.repository.searchAllCharacters(character, language: "")
                    let groups = Dictionary(grouping: rows, by: \.language)
                    let points = groups.keys.sorted().compactMap { name -> DialectPoint? in
                        guard let table = model.table(named: name) else { return nil }
                        let raw = (groups[name] ?? []).map(\.pronunciation).joined(separator: " / ")
                        var point = DialectPoint.make(table, grouping: .dictionary, reading: raw)
                        point?.voice = IPARequest(raw, table: table)
                        return point
                    }
                    map = ToolMapResult(points: points)
                } catch { model.error = error.localizedDescription }
            }
        }).sheet(item: $page) { CharacterReferenceDetail(page: $0) }
            .sheet(item: $map) { ToolsComparisonMap(points: $0.points, allowsRotation: true, title: character) }
    }
}

// Each column is one language; adjacent columns share node positions.
struct CorrespondenceDiagram: View {
    let links: [CorrespondenceLink]
    let languages: [String]
    var tables: [TablePackage] = []
    let choose: (CorrespondenceLink) -> Void
    var body: some View {
        let layout = CorrespondenceLayout(links: links, languages: languages)
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(layout.bands.enumerated()), id: \.element.link.id) { index, band in
                    Path(band.path).fill(Color(hue: Double(index % 12) / 12, saturation: 0.65, brightness: 0.8).opacity(0.6))
                        .onTapGesture { choose(band.link) }
                        .accessibilityLabel(band.link.left + " → " + band.link.right + " \(band.link.chars.count)")
                        .accessibilityAddTraits(.isButton)
                }
                ForEach(Array(languages.enumerated()), id: \.offset) { index, name in
                    Text(name).font(.caption.bold()).frame(width: CorrespondenceLayout.columnWidth, alignment: .leading)
                        .offset(x: CorrespondenceLayout.x(index), y: 12)
                }
                ForEach(layout.nodes) { node in
                    HStack(spacing: 1) {
                        Text(node.value).font(.caption).multilineTextAlignment(.center).minimumScaleFactor(0.65)
                        if tables.indices.contains(node.column) {
                            IPAPlayButton(request: .analyzed(node.value, table: tables[node.column]), compact: true)
                        }
                    }
                        .frame(width: node.rect.width, height: node.rect.height, alignment: .center)
                        .background(Color(uiColor: AppTheme.surface))
                        .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.7), lineWidth: 1.5))
                        .offset(x: node.rect.minX, y: node.rect.minY)
                }
            }.frame(width: layout.size.width, height: layout.size.height)
        }.frame(height: min(layout.size.height, 500))
    }
}
