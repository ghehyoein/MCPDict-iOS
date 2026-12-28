import SwiftUI

enum MapSearchKind: String, CaseIterable, Identifiable {
    case language = "語言", custom = "自選", region = "分區", administrative = "行政區"
    var id: String { rawValue }
}

struct DialectMapView: View {
    @AppStorage(CharacterSearchRange.preferenceKey) private var characterRange = ""
    @EnvironmentObject var model: AppModel
    @EnvironmentObject private var customPalette: CustomPalette
    @AppStorage("colorScheme") private var colorScheme = "atlas"
    @AppStorage("toneStyle") private var toneStyle = "baSheng"
    @AppStorage("pitchStyle") private var pitchStyle = "curve"
    @AppStorage(AppTypography.mapKey) private var mapSize = 16.0
    @AppStorage(AppTypography.readingKey) private var readingSize = 16.0
    @EnvironmentObject private var selector: LanguageSelectionState
    private var menuOpen: Bool { get { selector.expanded } nonmutating set { selector.expanded = newValue } }
    @State private var submittedNames = Set<String>()
    @AppStorage("baseMapStyle") private var baseMapStyle = "standard"
    @State private var center = TableLocation(longitude: 108, latitude: 34)
    private var names: Set<String> { model.selectedLanguageNames }
    private var namesBinding: Binding<Set<String>> { Binding(get: { names }, set: { model.selectLanguages($0) }) }
    @State private var character = ""
    @FocusState private var inputFocused: Bool
    @State private var activeCharacter = ""
    @State private var words = false
    @State private var mode: SearchMode = .character
    @AppStorage("mapCharacterNotes") private var noteMode: MapNoteMode = .onTap
    @State private var readingContext: MapReadingContext?
    @State private var comparison: MapToneSelection?
    @State private var showingPatterns = false
    @State private var choosingCharacter = false
    @State private var choosingTone = false
    private var title: String {
        if comparison != nil { return ui("聲調對比") }
        if showingPatterns { return ui("聲調格局") }
        return ui("語言地圖")
    }
    @AppStorage(MapToneOptions.key) private var toneSettings = ""
    @State private var pattern = ToneMapDisplay()
    @State private var editingTones = false
    @State private var comparingPoints = false
    @State private var comparisonNames = [String]()
    @State private var referenceName: String?
    private var toneCategories: [String] { toneIndex?.categories ?? [] }
    private var patternFocus: String { pattern.selection(in: toneCategories) }
    @State private var toneIndex: MapToneIndex?
    @State private var result: MapSearchResult?
    @State private var generation = 0
    @State private var querying = false
    @State private var searchTask: Task<MapSearchResult, Error>?
    @State private var projection = UUID()
    @State private var needsFit = false
    @State private var fit = 0
    private var tables: [TablePackage] { model.catalog?.tables ?? model.installed?.tables ?? [] }
    private var colorGrouping: TableGrouping { colorScheme == "dictionary" ? .dictionary : .atlas }
    @AppStorage(ReadingFormatPreferences.key) private var readingFormats = ""
    @State private var points = [DialectPoint]()
    @State private var pointsRevision = UUID()
    @State private var tableByName = [String: TablePackage]()
    @State private var orderingKey = ""
    @State private var orderedNames = [String]()
    @State private var cachedRanks = [String: Int]()
    private func rebuildMapTables() {
        tableByName = Dictionary(uniqueKeysWithValues: tables.map { ($0.name, $0) })
        orderingKey = ""
        toneIndex = nil
        rebuildPoints()
    }
    private func recolorPoints() {
        // A palette change reuses submitted readings and tone parts, including
        // long notes, instead of joining and parsing the complete results again.
        points = points.map { existing in
            guard let table = tableByName[existing.name],
                  let base = DialectPoint.make(table, grouping: colorGrouping) else { return existing }
            var point = existing
            point.color = customPalette.colors[table.name] ?? base.color
            return point
        }
        pointsRevision = UUID()
    }
    private func rebuildPoints(refit: Bool = false) {
        needsFit = needsFit || refit
        projection = UUID()
    }
    @MainActor private func projectPoints() async {
        let token = projection
        let group = result?.groups[activeCharacter] ?? [:]
        let key = selector.kind.rawValue + ":" + selector.grouping.rawValue
        let exploring = showingPatterns
        let display = pattern
        let options = exploring ? MapToneOptions.load(toneSettings) : MapToneOptions()
        let selected = exploring || result == nil ? names : submittedNames
        let ranking = orderingKey == key ? cachedRanks : nil
        let previous = orderedNames
        let tables = self.tables
        let category = comparison?.current
        let cachedTones = toneIndex
        let input = MapProjection(group: group, mode: result?.mode, tableByName: tableByName,
                                  colorGrouping: colorGrouping, colors: customPalette.colors,
                                  toneStyle: toneStyle, pitchStyle: pitchStyle, noteMode: noteMode)
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let ranks = ranking ?? ResultOrdering.ranks(tables, namespace: "dictionary")
            let order = ranking == nil ? ranks.keys.sorted { ranks[$0]! < ranks[$1]! } : previous
            let ordered: [String]
            if selected.count < order.count / 8 {
                ordered = selected.sorted { (ranks[$0] ?? Int.max) < (ranks[$1] ?? Int.max) }
            } else { ordered = order.filter { selected.contains($0) } }
            var tones: MapToneIndex?
            if category != nil || exploring {
                if let cachedTones, cachedTones.names == ordered, cachedTones.includesPatterns == exploring {
                    tones = cachedTones
                } else {
                    tones = try MapToneIndex(names: ordered, tables: input.tableByName, includePatterns: exploring)
                }
            }
            var resolved = display
            resolved.focus = display.selection(in: tones?.categories ?? [])
            let selectedClass: String? = exploring && resolved.mode == .category ? resolved.focus : category
            let pitches = selectedClass.flatMap { tones?.values(for: $0) }
            let projected = try input.project(ordered, pitches: pitches, patterns: exploring ? tones?.patterns : nil,
                                              display: resolved, options: options)
            return (ranks, order, projected, tones)
        }
        let built = await withTaskCancellationHandler {
            try? await task.value
        } onCancel: { task.cancel() }
        guard let built, !Task.isCancelled, projection == token else { return }
        if ranking == nil { cachedRanks = built.0; orderedNames = built.1; orderingKey = key }
        toneIndex = built.3
        points = built.2
        pointsRevision = UUID()
        if needsFit { fit += 1; needsFit = false }
        if input.colors != customPalette.colors || input.colorGrouping != colorGrouping { recolorPoints() }
    }
    var body: some View {
        NavigationStack {
            observedContent.appPageStyle()
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if comparison != nil {
                            Button(ui(showingPatterns ? "返回格局" : "返回漢字")) { changeComparison(nil) }
                                .accessibilityIdentifier("returnFromToneMap")
                        } else if showingPatterns {
                            Button(ui("返回地圖")) { setPatterns(false) }
                                .accessibilityIdentifier("closeTonePatterns")
                        } else { WordModeButton(words: $words) }
                    }
                    if !words { mapToolbar }
                }
                .sheet(item: $readingContext) { context in
                    if showingPatterns {
                        MapReadingSheet(context: context, compare: { showCategory($0.current) },
                                        addToComparison: { addPoint(context.table.name) })
                    } else {
                        MapReadingSheet(context: context, compare: { changeComparison($0) })
                    }
                }
                .sheet(isPresented: $choosingCharacter) {
                    MapCharacterSheet(choices: result?.choices ?? [], active: activeCharacter) { value in
                        activeCharacter = value
                        rebuildPoints()
                    }
                }
                .sheet(isPresented: $choosingTone) {
                    MapCategorySheet(categories: toneCategories) { selection in
                        pattern.focus = selection.current
                    }
                }
                .sheet(isPresented: $editingTones) {
                    ToneMapSettings(storage: $toneSettings)
                }
                .task { await model.start(); if model.catalog == nil { await model.loadCatalog() } }
                .onChange(of: model.installed?.databaseFile) { _, _ in resetResults() }
        }
    }
    private var observedContent: some View {
        VStack(spacing: 8) {
            if words { WordSearchScreen(map: true) }
            else {
                if let comparison {
                    toneControls(comparison)
                } else if showingPatterns {
                    patternControls
                    selectionRow
                } else {
                    LookupModes(mode: $mode).padding(.horizontal)
                    searchBar
                    selectionRow
                }
                mapContent.overlay {
                    if menuOpen { Color.clear.contentShape(Rectangle()).onTapGesture { menuOpen = false } }
                }
            }
        }
        .queryHistoryOverlay("map", presented: Binding(get: { inputFocused }, set: { inputFocused = $0 })) { entry in
            character = entry.query; mode = SearchMode(rawValue: entry.mode) ?? .character
            Task { await query() }
        }
        .onAppear { rebuildMapTables(); receiveHandoff() }
        .onChange(of: menuOpen) { _, open in
            if open { inputFocused = false }
        }
        .onChange(of: words) { _, _ in menuOpen = false; inputFocused = false }
        .onChange(of: model.mapHandoff?.id) { _, _ in receiveHandoff() }
        .onChange(of: model.tableRevision) { _, _ in rebuildMapTables() }
        .onChange(of: names) { _, current in
            if showingPatterns {
                comparisonNames.removeAll { !current.contains($0) }
                if let referenceName, !current.contains(referenceName) { self.referenceName = nil }
            }
            if result == nil || showingPatterns { rebuildPoints() }
        }
        .task(id: projection) { await projectPoints() }
        .onChange(of: pattern) { _, _ in if showingPatterns { rebuildPoints() } }
        .onChange(of: toneSettings) { _, _ in if showingPatterns { rebuildPoints() } }
        .onChange(of: noteMode) { old, new in
            if result?.mode == .character && (old == .always || new == .always) { rebuildPoints() }
        }
        .onChange(of: readingFormats) { _, _ in rebuildPoints() }
        .onChange(of: toneStyle) { _, _ in rebuildPoints() }
        .onChange(of: pitchStyle) { _, _ in rebuildPoints() }
        .onChange(of: characterRange) { _, _ in
            if let previous = result { Task { await query(queryOverride: previous.query, modeOverride: previous.mode, replaceInFlight: true) } }
        }
        .onChange(of: colorScheme) { _, _ in recolorPoints() }
        .onChange(of: customPalette.colors) { _, _ in recolorPoints() }
    }
    private var patternControls: some View {
        Picker(ui("聲調格局"), selection: $pattern.mode) {
            ForEach(MapToneMode.allCases, id: \.self) { Text(ui($0.rawValue)).tag($0) }
        }.pickerStyle(.segmented).padding(.horizontal)
    }

    private var selectionRow: some View {
        HStack(spacing: 10) {
            Button { menuOpen.toggle() } label: {
                HStack(spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        Text(ui("已選 \(names.count) 個語言點")).fixedSize()
                        Text(ui("\(names.count) 個語言點")).fixedSize()
                        Text(String(names.count))
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                }.contentShape(Rectangle())
            }.buttonStyle(.borderless)
                .accessibilityLabel(ui("已選 \(names.count) 個語言點"))
                .accessibilityIdentifier(menuOpen ? "" : "mapLanguageSelection")
            if showingPatterns {
                Button {
                    comparingPoints.toggle()
                } label: {
                    Label(ui("對照"), systemImage: "rectangle.split.3x1")
                        .padding(.vertical, 4).padding(.horizontal, 9)
                        .background(AppAccent.color.opacity(comparingPoints ? 0.15 : 0), in: Capsule())
                }
                .accessibilityAddTraits(comparingPoints ? .isSelected : [])
                .accessibilityIdentifier("mapComparePoints")
            } else if (result?.mode ?? mode) == .character {
                Menu {
                    Picker(ui("註釋"), selection: $noteMode) {
                        ForEach(MapNoteMode.allCases, id: \.self) { Text(ui($0.rawValue)).tag($0) }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(ui("註釋顯示"))
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                }
                .accessibilityIdentifier("mapNotes")
                .accessibilityValue(ui(noteMode.rawValue))
                Button(ui("聲調格局")) { setPatterns(true) }
                    .accessibilityIdentifier("mapTonePatterns")
                    .disabled(querying)
            }
        }.lineLimit(1).minimumScaleFactor(0.75)
        .opacity(menuOpen ? 0 : 1).allowsHitTesting(!menuOpen).accessibilityHidden(menuOpen)
        .overlay(alignment: .top) {
            if menuOpen { menu.fixedSize(horizontal: false, vertical: true).environment(\.mapLabelSize, min(25, max(5, mapSize))) }
        }.padding(.horizontal).zIndex(1)
    }

    private func toneControls(_ selection: MapToneSelection) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 5) {
                    ForEach(selection.categories, id: \.self) { name in
                        let active = name == selection.current
                        Button {
                            guard !active else { return }
                            comparison?.current = name
                            rebuildPoints()
                        } label: {
                            Text(name).font(.subheadline).padding(.horizontal, 11).frame(minHeight: 34)
                                .foregroundStyle(active ? AppAccent.color : Color.primary)
                                .background(active ? AppAccent.color.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                                            in: RoundedRectangle(cornerRadius: 12))
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("mapCategory-" + name).id(name)
                    }
                }.padding(.horizontal)
            }
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selection.current, initial: true) {
                proxy.scrollTo(selection.current, anchor: .center)
            }
        }
    }

    private func showCategory(_ name: String) {
        guard !name.isEmpty else { return }
        pattern = ToneMapDisplay(mode: .category, focus: name)
    }

    private func addPoint(_ name: String) {
        guard names.contains(name) else { return }
        if !comparisonNames.contains(name) { comparisonNames.append(name) }
        comparingPoints = true
    }

    private func clearPatternSession() {
        pattern = ToneMapDisplay()
        comparingPoints = false
        comparisonNames.removeAll()
        referenceName = nil
        choosingTone = false
        editingTones = false
    }

    private func setPatterns(_ enabled: Bool) {
        clearPatternSession()
        showingPatterns = enabled
        needsFit = false
        toneIndex = nil
        changeComparison(nil)
    }

    private func changeComparison(_ selection: MapToneSelection?) {
        inputFocused = false
        menuOpen = false
        comparison = selection
        if selection == nil && !showingPatterns { toneIndex = nil }
        rebuildPoints()
    }

    private func inspectReading(_ name: String) {
        guard let table = tableByName[name], !querying else { return }
        if showingPatterns {
            if comparingPoints { addPoint(name); return }
            let category = patternFocus
            readingContext = MapReadingContext(table: table, character: category.isEmpty ? ui("聲調格局") : category,
                                               lines: [], comparing: category.isEmpty ? nil : category)
            return
        }
        let comparing = comparison?.current
        guard let result, result.mode == .character else { return }
        let lines = comparing == nil ? result.groups[activeCharacter]?[name] ?? [] : []
        guard comparing != nil || !lines.isEmpty else { return }
        inputFocused = false
        readingContext = MapReadingContext(table: table, character: comparing ?? activeCharacter,
                                           lines: lines, comparing: comparing)
    }

    private var menu: some View {
        LanguageSelectionPanel(tables: model.installed?.tables ?? [], names: namesBinding, state: selector, entryID: "mapLanguageSelection",
                               finished: { if !showingPatterns { Task { await query() } } })
    }
    private var mapContent: some View {
        VStack(spacing: 8) {
            if !showingPatterns, comparison == nil, result?.mode == .note { NoteVariantPicker(query: result?.query ?? "") { variant in Task { await query(queryOverride: variant, modeOverride: .note) } }.padding(.horizontal) }
            if let comparison {
                Text(comparison.current + " · " + ui("\(points.count) 個語言點"))
                    .font(.caption).foregroundStyle(.secondary)
            } else if showingPatterns {
                if pattern.mode != .grid {
                    ToneMapStrip(categories: toneCategories, current: patternFocus, allowAll: pattern.mode == .chart,
                                 select: { pattern.focus = $0 }, open: { choosingTone = true })
                }
                ToneMapLegend(mode: pattern.mode, options: MapToneOptions.load(toneSettings))
            }
            NativeDialectMap(points: points, fit: fit, revision: pointsRevision, fontSize: min(25, max(5, mapSize)), readingSize: readingSize, mapStyle: baseMapStyle, showingPatterns: showingPatterns,
                             centerChanged: { center = $0 }, inspect: inspectReading, choose: choose)
                .overlay(alignment: .bottom) {
                    if !showingPatterns && comparison == nil && !inputFocused {
                        mapActions.padding(.bottom, 28)
                    }
                }
                .overlay {
                    if showingPatterns && comparingPoints {
                        ToneComparisonDock {
                            MapToneComparison(names: $comparisonNames, reference: $referenceName, tables: tableByName,
                                              selectedCategory: pattern.mode == .category ? patternFocus : nil,
                                              showCategory: showCategory, close: { comparingPoints = false })
                        }
                    }
                }
                .overlay { if querying { ProgressView().padding().background(.regularMaterial, in: Circle()) } }
        }
    }
    private var searchBar: some View {
        VStack(spacing: 0) {
                HStack {
                    TextField(mode.prompt, text: $character).queryInputBox().focused($inputFocused).onSubmit { Task { await query() } }
                    ReadingMarkerHelpButton()
                    QueryButton { Task { await query(replaceInFlight: true) } }
                }.queryHistoryAnchor("map").padding(.horizontal)
        }
    }

    private var mapActions: some View {
        HStack(spacing: 9) {
            if let result {
                if !result.choices.isEmpty {
                    Button { choosingCharacter = true } label: {
                        HStack(spacing: 4) {
                            GlyphChoiceText(activeCharacter)
                            Image(systemName: "chevron.up.chevron.down").font(.caption)
                        }.padding(.horizontal, 10).frame(minHeight: 36)
                            .background(AppAccent.color.opacity(0.14), in: Capsule())
                    }.accessibilityIdentifier("mapCharacterMenu")
                }
                CharacterRangeButton()
            }
            let status = result == nil ? ui("\(points.count) 個語言點") : ui("命中 \(points.count) 個語言點")
            SystemText(status, color: .secondaryLabel)
                .font(.caption).accessibilityIdentifier("mapPointStatus")
                .accessibilityHint(result == nil ? "" : ui("僅查已下載字表"))
        }
        .font(.subheadline).lineLimit(1).minimumScaleFactor(0.75)
        .padding(.horizontal, 13).frame(minHeight: 48)
        .background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.16), radius: 6, y: 2)
        .padding(.horizontal, 12)
    }

    @ToolbarContentBuilder private var mapToolbar: some ToolbarContent {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if showingPatterns {
                        Button(ui("聲調格局設定"), systemImage: "gearshape") {
                            menuOpen = false
                            editingTones = true
                        }.accessibilityIdentifier("mapToneSettings")
                    }
                    Menu {
                        Picker(ui("底圖"), selection: $baseMapStyle) {
                            ForEach(BaseMapStyle.allCases) { Text(ui($0.title)).tag($0.rawValue) }
                        }
                        ExternalMapMenu(location: center, name: ui("地圖中心"))
                        Divider()
                        Button(ui("更新目錄"), systemImage: "arrow.clockwise") {
                            Task { await model.loadCatalog() }
                        }.disabled(model.updating)
                    } label: { Image(systemName: "square.3.layers.3d") }
                    .accessibilityLabel(ui("地圖選項")).accessibilityIdentifier("mapOptions")
                    .simultaneousGesture(TapGesture().onEnded { menuOpen = false })
                    Button(ui("全覽"), systemImage: "arrow.up.left.and.arrow.down.right") { menuOpen = false; fit += 1 }
                }
    }
    private func choose(_ id: String) {
        guard let table = tables.first(where: { $0.id == id }) else { return }
        if showingPatterns && comparingPoints { addPoint(table.name) }
        else { model.tableDetail = table }
    }
    private func receiveHandoff() {
        guard let handoff = model.mapHandoff else { return }
        words = false
        showingPatterns = false; comparison = nil; toneIndex = nil; readingContext = nil
        choosingCharacter = false; clearPatternSession()
        model.mapHandoff = nil
        searchTask?.cancel(); generation += 1; querying = false; menuOpen = false
        character = handoff.result.query; mode = handoff.result.mode
        submittedNames = handoff.names; result = handoff.result; activeCharacter = handoff.character
        rebuildPoints(refit: true)
    }
    private func resetResults() {
        showingPatterns = false; comparison = nil; toneIndex = nil; readingContext = nil
        choosingCharacter = false; clearPatternSession()
        searchTask?.cancel(); generation += 1; querying = false; result = nil; activeCharacter = ""; rebuildPoints()
    }
    @MainActor private func query(queryOverride: String? = nil, modeOverride: SearchMode? = nil, replaceInFlight: Bool = false) async {
        if queryOverride == nil { QueryHistory.record(character, mode: mode, namespace: "map") }
        inputFocused = false
        let text = (queryOverride ?? character).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, (!querying || replaceInFlight) else { return }
        let requestedNames = names, requestedMode = modeOverride ?? mode
        generation += 1
        let token = generation
        searchTask?.cancel()
        let repository = model.repository
        let range = CharacterSearchRange(rawValue: characterRange) ?? .all
        let job = Task {
            try await repository.mapSearch(text, mode: requestedMode, names: requestedNames, characterRange: range)
        }
        searchTask = job
        querying = true
        defer { if token == generation { querying = false; searchTask = nil } }
        do {
            let found = try await job.value
            guard token == generation else { return }
            showingPatterns = false; comparison = nil; toneIndex = nil; readingContext = nil
            submittedNames = requestedNames; result = found; activeCharacter = found.initialCharacter
            rebuildPoints(refit: true)
        } catch { if token == generation { model.error = error.localizedDescription } }
    }
}

struct MapProjection {
    let group: [String: [MapSearchResult.Line]]
    let mode: SearchMode?
    let tableByName: [String: TablePackage]
    let colorGrouping: TableGrouping
    let colors: [String: String]
    let toneStyle, pitchStyle: String

    var noteMode: MapNoteMode = .onTap

    func project(_ ordered: [String], pitches: [String: String]? = nil,
                 patterns: [String: MapTonePattern]? = nil, display: ToneMapDisplay = ToneMapDisplay(),
                 options: MapToneOptions = MapToneOptions()) throws -> [DialectPoint] {
        var output = [DialectPoint]()
        output.reserveCapacity(ordered.count)
        for name in ordered {
            try Task.checkCancellation()
            let lines = group[name] ?? []
            guard let table = tableByName[name], patterns != nil || pitches != nil || mode == nil || !lines.isEmpty,
                  var point = DialectPoint.make(table, grouping: colorGrouping) else { continue }
            if let customColor = colors[table.name] { point.color = customColor }
            if var pattern = patterns?[name] {
                pattern.mode = display.mode
                pattern.highlight = display.focus
                pattern.options = options
                if display.mode == .category {
                    point.reading = pitches?[name] ?? "—"
                } else if pattern.cells.isEmpty {
                    point.reading = pattern.summary.isEmpty ? "—" : pattern.summary
                }
                point.tonePattern = pattern
                point.opensReading = true
                output.append(point)
                continue
            }
            if let pitches {
                point.reading = pitches[name] ?? "—"
                point.comparisonPitch = point.reading
                point.opensReading = true
                output.append(point)
                continue
            }
            var raw = Set<String>()
            let readings = lines.map(\.pronunciation).filter { raw.insert($0).inserted }.joined(separator: " / ")
            point.copyText = readings
            if mode == .character { point.opensReading = true }
            if mode == .note || (mode == .character && noteMode == .always) {
                var parts = [ToneDisplay.Part]()
                var noteParts = Set<Int>()
                var text = [String]()
                for line in lines {
                    if !parts.isEmpty { parts.append(.init(id: parts.count, base: "\n", pitch: "", tone: "", stacked: false)) }
                    parts += ToneDisplay.parts(line.pronunciation, table: table, style: toneStyle, pitchStyle: pitchStyle)
                    let note = mode == .note ? line.displayNote : line.note
                    if !note.isEmpty {
                        if mode == .character { noteParts.insert(parts.count) }
                        parts.append(.init(id: parts.count, base: "  " + note, pitch: "", tone: "", stacked: false))
                    }
                    text.append(note.isEmpty ? line.text : line.text + "  " + note)
                }
                point.reading = text.joined(separator: "\n")
                point.noteParts = noteParts.isEmpty ? nil : noteParts
                point.toneParts = parts
            } else if mode == .character {
                point.reading = readings
                point.toneParts = ToneDisplay.parts(readings, table: table, style: toneStyle, pitchStyle: pitchStyle)
            } else {
                var seen = Set<String>()
                point.reading = lines.map(\.fullText).filter { seen.insert($0).inserted }.joined(separator: " / ")
            }
            output.append(point)
        }
        return output
    }
}
