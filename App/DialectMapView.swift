import SwiftUI

enum MapSearchKind: String, CaseIterable, Identifiable {
    case language = "語言", custom = "自選", region = "分區", administrative = "行政區"
    var id: String { rawValue }
}

private enum MapPage: String, CaseIterable {
    case characters = "字表", words = "詞表", patterns = "聲調格局"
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
    @State private var page: MapPage = .characters
    private var showingPatterns: Bool { page == .patterns }
    @State private var mode: SearchMode = .character
    @AppStorage("mapCharacterNotes") private var noteMode: MapNoteMode = .onTap
    @State private var readingContext: MapReadingContext?
    @State private var comparison: MapToneSelection?
    @AppStorage(MapVisibilityPreference.key) private var showUnmatched = MapVisibilityPreference.defaultValue
    @State private var choosingTone = false
    @AppStorage(MapToneOptions.key) private var toneSettings = ""
    @State private var pattern = ToneMapDisplay()
    @State private var editingTones = false
    @State private var editingDisplay = false
    @State private var comparingPoints = false
    @State private var comparisonNames = [String]()
    @State private var referenceName: String?
    private var toneCategories: [String] { layer.categories }
    private var patternFocus: String { pattern.selection(in: toneCategories) }
    @State private var cache = MapLayerCache()
    @State private var layer = MapLayer()
    @State private var submission = UUID()
    @State private var sourceRevision = -1
    @State private var result: MapSearchResult?
    @State private var generation = 0
    @State private var querying = false
    @State private var searchTask: Task<MapSearchResult, Error>?
    @State private var projection = UUID()
    @State private var needsFit = false
    @State private var fit = 0
    @State private var fitMatches = false
    private var tables: [TablePackage] { model.availableTables }
    private var colorGrouping: TableGrouping { colorScheme == "dictionary" ? .dictionary : .atlas }
    @AppStorage(ReadingFormatPreferences.key) private var readingFormats = ""
    @State private var tableByName = [String: TablePackage]()
    @State private var nameByID = [String: String]()

    private func rebuildMapTables() {
        guard sourceRevision != model.tableRevision else { return }
        sourceRevision = model.tableRevision
        var byName = [String: TablePackage]()
        var byID = [String: String]()
        for table in tables {
            byName[table.name] = model.table(named: table.name) ?? table
            byID[table.id] = table.name
        }
        tableByName = byName
        nameByID = byID
        rebuildPoints()
    }
    private func rebuildPoints(refit: Bool = false) {
        needsFit = needsFit || refit
        projection = UUID()
    }
    @MainActor private func projectPoints() async {
        let token = projection
        guard page != .words, sourceRevision >= 0 else { return }
        let exploring = showingPatterns
        let selected = exploring || result == nil ? names : submittedNames
        let key = MapLayerCache.Order(revision: sourceRevision, kind: selector.kind, grouping: selector.grouping,
                                      schemes: selector.kind == .custom ? selector.custom : nil)
        let search = MapLayerCache.Search(submission: submission, character: activeCharacter, formats: readingFormats,
                                          tone: toneStyle, pitch: pitchStyle, notes: noteMode, showUnmatched: showUnmatched)
        let group: [String: [MapSearchResult.Line]] = exploring || comparison != nil ? [:] : (result?.groups[activeCharacter] ?? [:])
        let input = MapProjection(group: group, mode: result?.mode, tableByName: tableByName,
                                  colorGrouping: colorGrouping, colors: customPalette.colors,
                                  toneStyle: toneStyle, pitchStyle: pitchStyle, noteMode: noteMode, searchText: result?.query)
        let value = try? await cache.layer(input: input, tables: tables, orderKey: key, names: selected,
                                           search: search, display: exploring ? pattern : nil,
                                           options: exploring ? MapToneOptions.load(toneSettings) : MapToneOptions(),
                                           comparing: comparison?.current)
        guard var value, !Task.isCancelled, projection == token else { return }
        value.sourceProjection = token
        layer = value
        if needsFit { fitMatches = true; fit += 1; needsFit = false }
    }
    var body: some View {
        NavigationStack {
            observedContent.appPageStyle()
                .navigationTitle(ui("語言地圖")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if comparison != nil {
                            Button(ui("返回漢字")) { changeComparison(nil) }
                                .accessibilityIdentifier("returnFromToneMap")
                        } else {
                            pageMenu
                        }
                    }
                    if page != .words { mapToolbar }
                }
                .sheet(item: $readingContext) { context in
                    if showingPatterns {
                        MapReadingSheet(context: context, compare: { showCategory($0.current) },
                                        addToComparison: { addPoint(context.table.name) })
                    } else {
                        MapReadingSheet(context: context, compare: { changeComparison($0) })
                    }
                }
                .sheet(isPresented: $choosingTone) {
                    MapCategorySheet(categories: toneCategories) { selection in
                        pattern.focus = selection.current
                    }
                }
                .sheet(isPresented: $editingDisplay) {
                    MapDisplaySettings(notes: $noteMode, showUnmatched: $showUnmatched)
                }
                .sheet(isPresented: $editingTones) {
                    ToneMapSettings(storage: $toneSettings)
                }
                .task { await model.start(); if model.catalog == nil { await model.loadCatalog() } }
                .onChange(of: model.installed?.databaseFile) { _, _ in resetResults() }
        }
    }

    private var pageMenu: some View {
        Menu {
            Picker(ui("語言地圖"), selection: Binding(get: { page }, set: selectPage)) {
                ForEach(MapPage.allCases, id: \.self) { item in
                    Text(ui(item.rawValue)).tag(item)
                }
            }
        } label: {
            HStack(spacing: 2) {
                Text(" " + ui(page.rawValue)).lineLimit(1).minimumScaleFactor(0.65)
                Image(systemName: "chevron.up.chevron.down").font(.caption).fixedSize()
            }
        }
        .foregroundStyle(AppAccent.color)
        .accessibilityLabel(ui(page.rawValue))
        .accessibilityIdentifier("mapPageMenu")
    }

    @ViewBuilder private var mapHeader: some View {
        if let comparison {
            toneControls(comparison)
        } else if showingPatterns {
            patternControls
            selectionRow
        } else {
            LookupModes(mode: $mode).padding(.horizontal)
            searchBar
            selectionRow
            if let result {
                let count = result.groups[activeCharacter]?.count ?? 0
                Text(ui("查詢到 \(count) 個語言點的結果"))
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                    .accessibilityIdentifier("mapResultCount")
            }
        }
    }

    private var mapPage: some View {
        VStack(spacing: 8) {
            if page == .words { WordSearchScreen(map: true) }
            else {
                mapHeader
                mapContent.overlay {
                    if menuOpen { Color.clear.contentShape(Rectangle()).onTapGesture { menuOpen = false } }
                }
            }
        }
        .queryHistoryOverlay("map", presented: Binding(get: { inputFocused }, set: { inputFocused = $0 })) { entry in
            character = entry.query
            mode = SearchMode(rawValue: entry.mode) ?? .character
            Task { await query() }
        }
        .onChange(of: menuOpen) { _, open in if open { inputFocused = false } }
    }

    private var mapWithSelection: some View {
        mapPage
            .onAppear { rebuildMapTables(); receiveHandoff() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                Task { await cache.clear() }
            }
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
    }

    private var mapWithPatterns: some View {
        mapWithSelection
            .onChange(of: pattern) { _, _ in if showingPatterns { rebuildPoints() } }
            .onChange(of: toneSettings) { _, _ in if showingPatterns { rebuildPoints() } }
            .onChange(of: showUnmatched) { _, _ in
                if result != nil && !showingPatterns && comparison == nil { rebuildPoints() }
            }
            .onChange(of: noteMode) { old, new in
                if result?.mode == .character && (old == .always || new == .always) { rebuildPoints() }
            }
    }

    private var observedContent: some View {
        mapWithPatterns
            .onChange(of: readingFormats) { _, _ in rebuildPoints() }
            .onChange(of: toneStyle) { _, _ in rebuildPoints() }
            .onChange(of: pitchStyle) { _, _ in rebuildPoints() }
            .onChange(of: characterRange) { _, _ in
                // A range refresh belongs to the submitted search, including
                // its language selection. Note searches ignore this range.
                if let previous = result, previous.mode != .note {
                    let scope = submittedNames
                    Task { await query(queryOverride: previous.query, modeOverride: previous.mode, namesOverride: scope) }
                }
            }
            .onChange(of: colorScheme) { _, _ in rebuildPoints() }
            .onChange(of: customPalette.colors) { _, _ in rebuildPoints() }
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
            .frame(height: 44)
            .task(id: selection.current) {
                await Task.yield()
                if !Task.isCancelled { proxy.scrollTo(selection.current, anchor: .center) }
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

    private func selectPage(_ next: MapPage) {
        guard next != page else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if page == .words { WordLibrary.shared.selector.expanded = false }
            cancelQuery()
            clearPatternSession()
            page = next
            needsFit = false
            changeComparison(nil)
        }
    }

    private func changeComparison(_ selection: MapToneSelection?) {
        inputFocused = false
        menuOpen = false
        comparison = selection
        rebuildPoints()
    }

    private func inspectReading(_ name: String) {
        guard layer.sourceProjection == projection, !querying, showingPatterns == layer.showsPatterns,
              let table = tableByName[name] else { return }
        if showingPatterns {
            if comparingPoints { addPoint(name); return }
            let category = patternFocus
            readingContext = MapReadingContext(table: table, character: category.isEmpty ? ui("聲調格局") : category,
                                               lines: [], comparing: category.isEmpty ? nil : category)
            return
        }
        let comparing = comparison?.current
        guard let result else { return }
        let lines = comparing == nil ? result.groups[activeCharacter]?[name] ?? [] : []
        guard comparing != nil || !lines.isEmpty else { return }
        inputFocused = false
        let title = result.mode == .pronunciation ? result.query : activeCharacter
        readingContext = MapReadingContext(table: table, character: comparing ?? title,
                                           lines: lines, comparing: comparing, mode: result.mode, submittedNames: submittedNames,
                                           searchText: result.mode == .character ? nil : result.query)
    }

    private var menu: some View {
        LanguageSelectionPanel(tables: model.installed?.tables ?? [], names: namesBinding, state: selector, entryID: "mapLanguageSelection",
                               finished: { if !showingPatterns { Task { await query() } } })
    }
    private var mapContent: some View {
        VStack(spacing: 8) {
            if !showingPatterns, comparison == nil, let result, result.mode == .note {
                NoteVariantPicker(query: result.query) { variant in
                    let scope = submittedNames
                    Task { await query(queryOverride: variant, modeOverride: .note, namesOverride: scope) }
                }.padding(.horizontal)
            }
            if let comparison {
                Text(comparison.current + " · " + ui("\(layer.points.count) 個語言點"))
                    .font(.caption).foregroundStyle(.secondary)
            } else if showingPatterns {
                if pattern.mode != .grid {
                    ToneMapStrip(categories: toneCategories, current: patternFocus,
                                 select: { pattern.focus = $0 }, open: { choosingTone = true })
                }
                ToneMapLegend(mode: pattern.mode, options: MapToneOptions.load(toneSettings))
            } else if let result, !inputFocused {
                mapActions(result)
            }
            NativeDialectMap(points: layer.points, fit: fit, revision: layer.revision, fontSize: min(25, max(5, mapSize)), readingSize: readingSize, mapStyle: baseMapStyle, showingPatterns: layer.showsPatterns, fitMatches: fitMatches,
                             centerChanged: { center = $0 }, inspect: inspectReading, choose: choose)
                .overlay {
                    if showingPatterns && comparingPoints {
                        ToneComparisonDock {
                            MapToneComparison(names: $comparisonNames, reference: $referenceName, tables: tableByName,
                                              selectedCategory: pattern.mode == .category ? patternFocus : nil,
                                              showCategory: showCategory, close: { comparingPoints = false })
                        }
                    }
                }
                .overlay { if querying || showingPatterns != layer.showsPatterns { ProgressView().padding().background(.regularMaterial, in: Circle()) } }
        }
    }
    private var searchBar: some View {
        VStack(spacing: 0) {
                HStack {
                    TextField(mode.prompt, text: $character).queryInputBox().focused($inputFocused).onSubmit { Task { await query() } }
                    ReadingMarkerHelpButton()
                    QueryButton { Task { await query() } }
                }.queryHistoryAnchor("map").padding(.horizontal)
        }
    }

    private func mapActions(_ result: MapSearchResult) -> some View {
        HStack(spacing: 4) {
            if !result.choices.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack {
                            ForEach(result.choices, id: \.self) { variant in
                                Button {
                                    guard activeCharacter != variant else { return }
                                    activeCharacter = variant
                                    rebuildPoints()
                                } label: { GlyphChoiceText(variant) }
                                .buttonStyle(.bordered)
                                .tint(variant == activeCharacter ? AppAccent.color : .gray)
                                .accessibilityIdentifier("mapCharacter-" + variant)
                                .accessibilityAddTraits(variant == activeCharacter ? .isSelected : [])
                                .id(variant)
                            }
                        }.padding(.horizontal)
                    }
                    .accessibilityIdentifier("mapCharacterVariants")
                    .task(id: submission) {
                        guard !activeCharacter.isEmpty else { return }
                        await Task.yield()
                        if !Task.isCancelled { proxy.scrollTo(activeCharacter, anchor: .center) }
                    }
                }
            } else {
                Spacer(minLength: 0)
            }
            CharacterRangeButton().padding(.trailing)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var mapToolbar: some ToolbarContent {
        MapToolbar(style: $baseMapStyle, center: center, busy: model.updating, tones: showingPatterns,
                   openSettings: comparison == nil ? openDisplaySettings : nil,
                   closeSelection: { menuOpen = false; inputFocused = false },
                   updateCatalog: { Task { await model.loadCatalog() } },
                   overview: { fitMatches = false; fit += 1 })
    }

    private func openDisplaySettings() {
        if showingPatterns { editingTones = true }
        else { editingDisplay = true }
    }

    private func choose(_ id: String) {
        guard let name = nameByID[id], let table = tableByName[name], showingPatterns == layer.showsPatterns else { return }
        if showingPatterns && comparingPoints { addPoint(table.name) }
        else { model.tableDetail = table }
    }
    private func cancelQuery() {
        generation += 1
        searchTask?.cancel()
        searchTask = nil
        querying = false
    }

    private func receiveHandoff() {
        guard let handoff = model.mapHandoff else { return }
        if page == .words { WordLibrary.shared.selector.expanded = false }
        page = .characters
        comparison = nil; submission = UUID(); readingContext = nil
        clearPatternSession()
        model.mapHandoff = nil
        cancelQuery(); menuOpen = false; inputFocused = false
        character = handoff.result.query; mode = handoff.result.mode
        submittedNames = handoff.names; result = handoff.result; activeCharacter = handoff.character
        rebuildPoints(refit: true)
    }
    private func resetResults() {
        if showingPatterns { page = .characters }
        comparison = nil; submission = UUID(); readingContext = nil
        clearPatternSession()
        cancelQuery(); result = nil; activeCharacter = ""; rebuildPoints()
    }
    @MainActor private func query(queryOverride: String? = nil, modeOverride: SearchMode? = nil,
                                  namesOverride: Set<String>? = nil) async {
        if queryOverride == nil { QueryHistory.record(character, mode: mode, namespace: "map") }
        inputFocused = false
        let text = (queryOverride ?? character).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let requestedNames = namesOverride ?? names, requestedMode = modeOverride ?? mode
        cancelQuery()
        let token = generation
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
            submission = UUID()
            submittedNames = requestedNames; result = found; activeCharacter = found.initialCharacter
            if page == .characters {
                comparison = nil
                readingContext = nil
                rebuildPoints(refit: true)
            }
        } catch { if token == generation { model.error = error.localizedDescription } }
    }
}

struct MapProjection {
    let group: [String: [MapSearchResult.Line]]
    let mode: SearchMode?
    let tableByName: [String: TablePackage]
    let colorGrouping: TableGrouping
    var colors: [String: String]
    let toneStyle, pitchStyle: String

    var noteMode: MapNoteMode = .onTap
    var searchText: String? = nil

    func project(_ ordered: [String], pitches: [String: String]? = nil,
                 patterns: [String: MapTonePattern]? = nil, display: ToneMapDisplay = ToneMapDisplay(),
                 options: MapToneOptions = MapToneOptions(), showUnmatched: Bool = false) throws -> [DialectPoint] {
        var output = [DialectPoint]()
        output.reserveCapacity(ordered.count)
        for name in ordered {
            try Task.checkCancellation()
            let lines = group[name] ?? []
            guard let table = tableByName[name], patterns != nil || pitches != nil || mode == nil || !lines.isEmpty || showUnmatched,
                  var point = DialectPoint.make(table, grouping: colorGrouping, overrideColor: colors[name]) else { continue }
            if var pattern = patterns?[name] {
                pattern.mode = display.mode
                pattern.highlight = display.focus
                pattern.options = options
                if display.mode == .category {
                    point.reading = pitches?[name] ?? "—"
                } else if pattern.cells.isEmpty {
                    point.reading = pattern.visibleTones.isEmpty ? "—" : pattern.summary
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
            if mode == nil || lines.isEmpty {
                output.append(point)
                continue
            }
            point.opensReading = true
            if mode == .pronunciation {
                try projectPronunciations(lines, onto: &point)
                output.append(point)
                continue
            }
            var raw = Set<String>()
            let readings = try lines.compactMap { line -> String? in
                try Task.checkCancellation()
                return raw.insert(line.pronunciation).inserted ? line.pronunciation : nil
            }.joined(separator: " / ")
            point.copyText = readings
            if mode == .note || (mode == .character && noteMode == .always) {
                var parts = [ToneDisplay.Part]()
                var noteParts = Set<Int>()
                var text = [String]()
                for line in lines {
                    try Task.checkCancellation()
                    if !parts.isEmpty { parts.append(.init(id: parts.count, base: "\n", pitch: "", tone: "", stacked: false)) }
                    parts += ToneDisplay.parts(line.pronunciation, table: table, style: toneStyle, pitchStyle: pitchStyle,
                                               matching: mode == .note ? searchText : nil)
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
            }
            output.append(point)
        }
        return output
    }

    // Many homophones share a pronunciation. Parse its markers once per point,
    // keeping the first-seen order of both copy text and compact glyph labels.
    private func projectPronunciations(_ lines: [MapSearchResult.Line], onto point: inout DialectPoint) throws {
        var markers = [String: String]()
        var readings = [String]()
        var seen = Set<String>()
        var labels = [String]()
        for line in lines {
            try Task.checkCancellation()
            let marker: String
            if let cached = markers[line.pronunciation] {
                marker = cached
            } else {
                marker = ReadingMarkers.note("", pronunciation: line.pronunciation)
                markers[line.pronunciation] = marker
                readings.append(line.pronunciation)
            }
            let label = marker.isEmpty ? line.text : line.text + "  " + marker
            if seen.insert(label).inserted { labels.append(label) }
        }
        point.copyText = readings.joined(separator: " / ")
        point.reading = labels.joined(separator: " / ")
    }
}
