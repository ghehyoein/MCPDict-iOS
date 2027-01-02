import SwiftUI

@main
struct MCPDictApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = AppModel()
    init() { AppTheme.configureTabBar() }
    var body: some Scene {
        WindowGroup { RootView().environmentObject(model)
            .task { CacheMaintenance.scheduled(); try? RecentDeletions.shared.prune(); await model.start() }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification), perform: InputClearButton.update)
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidChangeNotification), perform: InputClearButton.update)
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification), perform: InputClearButton.update)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                CacheMaintenance.releaseMemory()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { CacheMaintenance.scheduled(); try? RecentDeletions.shared.prune(); model.checkTableGuidance() }
            }
        }
    }
}

struct SavedReading: Identifiable, Codable {
    var id = UUID()
    let reading: Reading
    var note = ""
    var books: Set<UUID>? = nil
    var membership: Set<UUID> { books ?? [VocabularyBook.original.id] }
}

@MainActor
final class AppModel: ObservableObject {
    let repository: DictionaryRepository
    let tableStore: TableStore
    @Published var dictionaryWords = false
    let languageSelection: LanguageSelectionState
    let customPalette: CustomPalette
    let customEditorSelection: LanguageSelectionState
    let gameLanguageSelection: LanguageSelectionState
    let longTextLanguageSelection: LanguageSelectionState
    @Published var activeTab = 0
    @Published var openTableDownloads = false
    @Published var tableGuidancePrompt: TableGuidancePrompt?
    private var guidanceReady = false
    private var guidance: TableGuidanceSchedule { TableGuidanceSchedule(defaults: selectionCache.defaults) }
    func checkTableGuidance() {
        guard guidanceReady, !updating, !searching, error == nil, tableDetail == nil,
              tableGuidancePrompt == nil, let prompt = guidance.due() else { return }
        guidance.presented(prompt)
        tableGuidancePrompt = prompt
    }
    func showTableDownloads() { activeTab = 4; openTableDownloads = true }
    func downloadAllTables() async {
        showTableDownloads()
        guard await loadCatalog(), let catalog else { return }
        downloadTables(Set(catalog.tables.map(\.id)))
    }
    @Published var mapHandoff: MapHandoff?
    func openResultOnMap(_ character: String) {
        let mode: SearchMode = resultMode == .note ? .note : .character
        var found = MapSearchResult(mode: mode, query: resultQuery)
        found.choices = resultCharacters
        if !found.choices.contains(character) { found.choices.append(character) }
        // Preserve the submitted dictionary result, even if the draft selection has since changed.
        let choices = Set(found.choices)
        var seen = [String: [String: Set<MapSearchResult.Line>]]()
        for row in results {
            let line = MapSearchResult.Line(text: row.pronunciation, pronunciation: row.pronunciation, note: row.note)
            for c in row.characters where !c.isWhitespace {
                let key = String(c)
                if choices.contains(key), seen[key, default: [:]][row.language, default: []].insert(line).inserted {
                    found.groups[key, default: [:]][row.language, default: []].append(line)
                }
            }
        }
        let names = Set(resultCoverage?.names ?? results.map(\.language))
        mapHandoff = MapHandoff(character: character, result: found, names: names)
        activeTab = 2
    }
    @Published var tableDetail: TablePackage?
    @Published var installed: TableInstallation? { didSet { rebuildTableLookup() } }
    @Published var catalog: TableCatalog? { didSet { rebuildTableLookup() } }
    @Published var languages = [String]() { didSet { if selectedLanguages == nil { selectedLanguageNames = Set(languages) } } }
    private(set) var resultRevision = 0
    // Only retain a small grid across arrangement changes, never across searches.
    private var cachedGrid: ResultTableIndex?
    func resultGrid(for revision: Int) async -> ResultTableIndex? {
        guard revision == resultRevision else { return nil }
        if let cachedGrid { return cachedGrid }
        guard let grid = await ResultTableIndex.prepare(results),
              !Task.isCancelled, revision == resultRevision else { return nil }
        if results.count <= 20_000 && grid.characters.count <= 128 { cachedGrid = grid }
        return grid
    }
    private(set) var resultCoverage: DictionaryCoverage?
    private(set) var characterMatches: DictionaryPointMatches?
    @Published var results = [Reading]() {
        didSet {
            resultRevision += 1
            cachedGrid = nil; characterGroupCache = [:]; completeCharacterIndex = false; homophoneCache = nil
            resultCoverage = nil; characterMatches = nil
        }
    }
    @Published var resultMode: SearchMode = .character
    @Published var resultQuery = ""
    @Published var resultCharacters = [String]()
    @Published var selectedResultCharacter = "" {
        didSet {
            characterMatches = resultMode == .pronunciation ? resultCoverage?.all
                : resultCoverage?.matches(for: characterGroupCache[selectedResultCharacter] ?? [])
        }
    }
    @Published var downloading = false
    @Published var downloadedCount = 0
    @Published var tableProgress = 0.0
    @Published var removing = false
    @Published private(set) var notebook = NotebookArchive() {
        didSet { savedMemberships = notebook.entries.reduce(into: [:]) { $0[ReadingContentKey($1.reading)] = $1.membership } }
    }
    var favorites: [SavedReading] {
        get { notebook.entries }
        set { notebook.entries = newValue }
    }
    var visibleFavorites: [SavedReading] {
        favorites.filter { !$0.membership.isDisjoint(with: notebook.selected) }
    }
    @Published var query = ""
    @Published var mode: SearchMode = .character
    @Published var language = ""
    @Published var selectedLanguages: [String]? { didSet { selectedLanguageNames = Set(selectedLanguages ?? languages) } }
    private(set) var selectedLanguageNames = Set<String>()
    @Published var error: String?
    @Published var status = "尚未下載詞典"
    @Published var updating = false
    @Published var searching = false
    @Published var hasMore = false
    private var lastSearchWasHomophone = false
    private var lastSearch: (String, SearchMode, String, [String]?)?
    func readingsForCopy(_ characters: [String], language: String?, submittedNames: Set<String>? = nil) async throws -> [Reading] {
        // Map results keep their own submitted scope even after the shared selector changes.
        let scope = submittedNames == nil ? lastSearch : nil
        let languages = language.map { [$0] } ?? submittedNames.map { Array($0) } ?? scope?.3
        let ranges = CharacterSearchRange(rawValue: UserDefaults.standard.string(forKey: CharacterSearchRange.preferenceKey) ?? "") ?? .all
        let choices = try await CharacterRangeIndex.shared.filter(characters, range: ranges)
        let rows = try await repository.searchAllCharacters(choices.joined(), language: language ?? scope?.2 ?? "",
                                                            languages: languages)
        let tables = installed?.tables ?? []
        return await Task.detached(priority: .userInitiated) {
            ResultOrdering.sorted(rows, ranks: ResultOrdering.ranks(tables, namespace: "dictionary"))
        }.value
    }
    private struct RankKey: Equatable {
        let revision: Int
        let kind: MapSearchKind
        let grouping: TableGrouping
        let schemes: CustomLanguageSchemes?
    }
    private var rankCache: (RankKey, [String: Int])?
    private var searchTask: Task<PreparedDictionarySearch, Error>?
    private var generation = 0 {
        didSet { searchTask?.cancel(); searchTask = nil }
    }
    private var started = false
    private var updateTask: Task<Void, Never>?
    private var latestDownloadedCount = 0
    private var lastDownloadProgress = -Double.infinity
    private var lastDownloadStatus = -Double.infinity
    private func reportDownloadCount(_ count: Int, total: Int) {
        latestDownloadedCount = count
        let now = ProcessInfo.processInfo.systemUptime
        guard count == total || now - lastDownloadProgress >= 0.1 else { return }
        lastDownloadProgress = now
        downloadedCount = count; tableProgress = 0.9 * Double(count) / Double(max(1, total))
    }
    private func reportDownloadStatus(_ message: String) {
        let now = ProcessInfo.processInfo.systemUptime
        guard message.hasPrefix("正在") || now - lastDownloadStatus >= 0.1 else { return }
        lastDownloadStatus = now; status = message
    }
    private let favoritesURL: URL
    private let selectionCache: LanguageSelectionCache
    init(defaults: UserDefaults = .standard, favoritesURL: URL? = nil) {
        if defaults.object(forKey: "colorScheme") == nil {
            defaults.set(defaults.string(forKey: "dictionaryPalette") ?? defaults.string(forKey: "mapPalette") ?? "atlas", forKey: "colorScheme")
        }
        ToneMapDisplay.migrate(defaults)
        selectionCache = LanguageSelectionCache(defaults: defaults)
        languageSelection = LanguageSelectionState(namespace: "dictionary", defaults: defaults)
        customPalette = CustomPalette(source: languageSelection)
        customEditorSelection = LanguageSelectionState(namespace: "customEditors", defaults: defaults)
        gameLanguageSelection = LanguageSelectionState(namespace: "games", defaults: defaults)
        longTextLanguageSelection = LanguageSelectionState(namespace: "longText", defaults: defaults)
        let repository = DictionaryRepository()
        self.repository = repository
        #if DEBUG
        tableStore = TableStore(repository: repository, root: UITestFixtures.withdrawnRoot)
        #else
        tableStore = TableStore(repository: repository)
        #endif
        self.favoritesURL = favoritesURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("favorites.json")
    }
    func start() async {
        guard !started else { return }; started = true
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-fixture") {
            UserDefaults.standard.set("hant", forKey: "uiLanguage")
            if ProcessInfo.processInfo.arguments.contains("--homophone-fixture"),
               let root = Bundle.main.resourceURL?.appendingPathComponent("BundledTables"),
               let data = try? Data(contentsOf: root.appendingPathComponent("catalog.json")),
               let source = try? JSONDecoder().decode(TableCatalog.self, from: data),
               let shanghai = source.tables.first(where: { $0.name == "上海" }) {
                try? await repository.open(root.appendingPathComponent("bundled.db"))
                // The panel restores its mode-specific selection after the tables load.
                // Seed it too, so previous UI tests cannot discard this point.
                languageSelection.resetFixture()
                selectionCache.save([shanghai.name], for: languageSelection.key)
                QueryHistory.clear("dictionary")
                QueryHistory.clear("map")
                catalog = source
                installed = TableInstallation(catalogVersion: source.version, tables: [shanghai], databaseFile: nil)
                languages = [shanghai.name]
                selectLanguages([shanghai.name])
                return
            }
            let fixture = UITestFixtures.catalog
            catalog = fixture
            installed = TableInstallation(catalogVersion: "ui-test", tables: fixture.tables, databaseFile: nil)
            if let root = UITestFixtures.withdrawnRoot {
                do {
                    try UITestFixtures.seedWithdrawnTables(in: root, tables: fixture.tables)
                    installed = try await tableStore.restore()
                } catch { self.error = error.localizedDescription; return }
                catalog = TableCatalog(schemaVersion: fixture.schemaVersion, version: fixture.version,
                                       sourceRepository: fixture.sourceRepository, sourceCommit: fixture.sourceCommit,
                                       scope: fixture.scope, tables: Array(fixture.tables.prefix(1)))
            }
            languages = fixture.tables.map(\.name)
            if ProcessInfo.processInfo.arguments.contains("--reset-selection") {
                QueryHistory.clear("dictionary")
                QueryHistory.clear("map")
                for book in RimeCategory.allCases.flatMap(\.books) {
                    UserDefaults.standard.removeObject(forKey: RimeOptions.key(book))
                }
                for key in ["mapCharacterNotes", MapToneOptions.key, IPAPlayback.preferenceKey, MapVisibilityPreference.key, CharacterSearchRange.preferenceKey, "resultArrangement", "favoriteAction", FavoritePreferences.defaultsKey, ReferencePreferences.key, OnlineDictionaryPreferences.key, ReadingFormatPreferences.key, ComparisonPalette.key, "autoClearCache", "longTextFormat", "longTextLanguage", "gameLanguage", "glyphStandard", "notebookCategory", "notebookCategories", "colorScheme", AppTypography.interfaceKey, AppTypography.mapKey, AppTypography.readingKey] { UserDefaults.standard.removeObject(forKey: key) }
                for namespace in ["dictionary", "map", "downloads", "games", "longText"] {
                    selectionCache.defaults.removeObject(forKey: "languageSelection." + namespace)
                    selectionCache.defaults.removeObject(forKey: "selectionMode." + namespace)
                    for mode in MapSearchKind.allCases {
                        for prefix in ["languageSelection.", "grouping.", "roles."] { selectionCache.defaults.removeObject(forKey: prefix + namespace + "." + mode.rawValue) }
                        for grouping in TableGrouping.allCases { selectionCache.defaults.removeObject(forKey: "regionNode." + namespace + "." + mode.rawValue + grouping.rawValue) }
                    }
                    selectionCache.defaults.removeObject(forKey: "island." + namespace)
                    selectionCache.defaults.removeObject(forKey: "history." + namespace)
                    selectionCache.defaults.removeObject(forKey: "transitions." + namespace)
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--reset-selection") { languageSelection.resetFixture(); customEditorSelection.resetFixture(); gameLanguageSelection.resetFixture(); longTextLanguageSelection.resetFixture() }
            if UITestFixtures.withdrawnRoot == nil { try? await repository.open(UITestFixtures.database()) }
            restoreLanguageSelection()
            if ProcessInfo.processInfo.arguments.contains("--notebook-list-fixture") {
                favorites = (0..<35).map { index in
                    SavedReading(reading: Reading(id: Int64(index), characters: "好", language: "示例語言點", pronunciation: "hæ3", note: String(repeating: "完整注釋內容", count: 15)))
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--busy-fixture") { updating = true; downloading = true }
            status = ""
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--table-guidance-welcome") || arguments.contains("--table-guidance-update") {
                if arguments.contains("--reset-guidance") {
                    for key in selectionCache.defaults.dictionaryRepresentation().keys where key.hasPrefix("tableGuidance.") {
                        selectionCache.defaults.removeObject(forKey: key)
                    }
                }
                guidance.prepare(existingInstallation: arguments.contains("--table-guidance-update"),
                                 now: Date().addingTimeInterval(-31 * 24 * 60 * 60))
                guidanceReady = true
                checkTableGuidance()
            }
            if ProcessInfo.processInfo.arguments.contains("--catalog-progress-fixture") {
                updating = true; tableProgress = 0.5; status = "正在取得字表目錄…"
            }
            return
        }
        #endif
        updating = true; status = "正在準備內置字表…"
        defer { updating = false; checkTableGuidance() }
        let existingInstallation = await tableStore.hasPreviousInstallation()
        guidance.prepare(existingInstallation: existingInstallation)
        // Remove the retired optional map-provider setting on upgrade.
        UserDefaults.standard.removeObject(forKey: "mapTilerKey")
        do {
            try restoreNotebook()
        } catch { self.error = "收藏讀取失敗：\(error.localizedDescription)" }
        do {
            try await tableStore.installBundledTablesIfNeeded()
            installed = try await tableStore.restore()
            catalog = await tableStore.cachedCatalog()
            languages = try await repository.languages()
            guidanceReady = true
            restoreLanguageSelection()
            status = "已下載 \(installed?.tables.count ?? 0) 份字表"
            let originalFile = installed?.databaseFile
            Task(priority: .utility) { [weak self] in
                guard let self else { return }
                if let optimized = try? await self.tableStore.optimizeStorageIfNeeded(),
                   self.installed?.databaseFile == originalFile {
                    self.installed = optimized
                }
            }
        } catch { self.error = error.localizedDescription }
    }
    func search(more: Bool = false, queryOverride: String? = nil, modeOverride: SearchMode? = nil,
                homophonesOnly: Bool = false) async {
        generation += 1
        let token = generation
        searching = true
        defer { if token == generation { searching = false; searchTask = nil } }
        // Selecting a result variant must never overwrite the editable input.
        // A picker action refines the submitted results. A selection still
        // being edited must not silently become the new search scope.
        let request: PreparedDictionarySearch.Request
        if more, let lastSearch {
            request = lastSearch
        } else if let queryOverride, let lastSearch {
            request = (queryOverride, modeOverride ?? lastSearch.1, lastSearch.2, lastSearch.3)
        } else {
            request = (queryOverride ?? query, modeOverride ?? mode, language, selectedLanguages)
        }
        let characterRange = CharacterSearchRange(rawValue: UserDefaults.standard.string(forKey: CharacterSearchRange.preferenceKey) ?? "") ?? .all
        let exact = request.1 == .pronunciation && ((more || queryOverride != nil) ? lastSearchWasHomophone : homophonesOnly)
        let previous = more ? results : []
        let tables = installed?.tables ?? []
        let allLanguages = more || queryOverride != nil ? resultCoverage?.names : (languages.isEmpty ? nil : languages)
        let rankKey = RankKey(revision: tableRevision, kind: languageSelection.kind, grouping: languageSelection.grouping,
                              schemes: languageSelection.kind == .custom ? languageSelection.custom : nil)
        let cachedRanks = rankCache?.0 == rankKey ? rankCache?.1 : nil
        let task = Task.detached(priority: .userInitiated) { [repository] in
            try await PreparedDictionarySearch.run(request, tables: tables, range: characterRange,
                                                   repository: repository, previous: previous, cachedRanks: cachedRanks,
                                                   allLanguages: allLanguages, grouping: rankKey.grouping, schemes: rankKey.schemes,
                                                   homophonesOnly: exact)
        }
        searchTask = task
        do {
            let prepared = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard token == generation, !Task.isCancelled else { return }
            rankCache = (rankKey, prepared.ranks)
            results = prepared.rows
            resultCoverage = prepared.coverage
            characterGroupCache = prepared.groups
            completeCharacterIndex = request.1 != .pronunciation
            homophoneCache = prepared.homophones
            lastSearch = request
            lastSearchWasHomophone = exact
            resultMode = request.1; resultQuery = prepared.coverage == nil ? "" : request.0
            resultCharacters = prepared.characters
            selectedResultCharacter = (request.1 == .character ? prepared.characters.first { prepared.groups[$0] != nil } : nil) ?? resultCharacters.first ?? ""
            hasMore = false
        } catch is CancellationError { return }
        catch { if token == generation { self.error = error.localizedDescription } }
    }
    func resetSettings() {
        let defaults = selectionCache.defaults
        let keys = [IPAPlayback.preferenceKey, MapVisibilityPreference.key, "appearance", "uiLanguage", "glyphStandard", "gameLanguage", AppTypography.interfaceKey, AppTypography.mapKey,
                    AppTypography.readingKey, "toneStyle", "pitchStyle", "colorScheme", "dictionaryPalette",
                    "mapPalette", "mapCharacterNotes", MapToneOptions.key, "wordSpelling", "uniqueSchemeRows", "baseMapStyle", "resultArrangement", CharacterSearchRange.preferenceKey, "preferredMapApp", ReferencePreferences.key, OnlineDictionaryPreferences.key, ReadingFormatPreferences.key, ComparisonPalette.key, "autoClearCache", "longTextFormat", "longTextLanguage"]
        let prefixes = ["rimeOptions.", "languageSelection.", "selectionMode.", "grouping.", "roles.", "regionNode.", "island.", "history.", "islandMode.", "historyMode.", "transitions."]
        for key in defaults.dictionaryRepresentation().keys where keys.contains(key) || prefixes.contains(where: key.hasPrefix) {
            defaults.removeObject(forKey: key)
        }
        languageSelection.resetDefaults(); customEditorSelection.resetDefaults(); gameLanguageSelection.resetDefaults(); longTextLanguageSelection.resetDefaults()
        customPalette.select("")
        selectedLanguages = nil; language = ""
        query = ""; mode = .character; generation += 1; searching = false
        results = []; resultQuery = ""; resultCharacters = []; selectedResultCharacter = ""; hasMore = false; lastSearch = nil; mapHandoff = nil
        settingsRevision += 1
    }
    @Published var settingsRevision = 0
    func downloadableIDs(_ selection: Set<String>) -> Set<String> {
        // Only catalog entries can be missing/update; use the cached lookup rather
        // than scanning every available table on each progress notification.
        selection.filter { downloadStates[$0] == .missing || downloadStates[$0] == .update }
    }
    @discardableResult
    func loadCatalog() async -> Bool {
        guard !updating else { return false }
        var succeeded = false
        updating = true; tableProgress = 0
        status = "正在取得字表目錄…"
        let task = Task {
            defer { updating = false; updateTask = nil }
            do {
                let refreshed = try await tableStore.refreshCatalog(progress: { fraction in
                    await MainActor.run { self.tableProgress = fraction }
                })
                installed = refreshed.installation
                catalog = refreshed.catalog
                guidance.catalogChecked()
                succeeded = true
                status = "目錄已更新 · 已下載 \(installed?.tables.count ?? 0) 份字表"
            } catch { status = "檢查失敗，現有資料仍可使用"; self.error = error.localizedDescription }
        }
        updateTask = task
        await task.value
        return succeeded
    }
    func downloadTables(_ selection: Set<String>) {
        let selection = downloadableIDs(selection)
        guard !updating, !selection.isEmpty, let catalog else { return }
        updating = true; downloading = true; downloadedCount = 0; tableProgress = 0
        status = "正在下載字表…"
        latestDownloadedCount = 0; lastDownloadProgress = -Double.infinity; lastDownloadStatus = -Double.infinity
        updateTask = Task {
            defer {
                downloadedCount = latestDownloadedCount
                updating = false; downloading = false; updateTask = nil
            }
            do {
                let result = try await tableStore.download(catalog, selected: selection, completedCount: { count in
                    await MainActor.run { self.reportDownloadCount(count, total: selection.count) }
                }) { message in
                    await MainActor.run { self.reportDownloadStatus(message) }
                }
                installed = result.installation
                try await refreshAfterTables()
                tableProgress = result.cancelled || result.failure != nil ? tableProgress : 1
                if let failure = result.failure { status = "已保留完成的字表"; error = failure }
                else { status = result.cancelled ? "已取消，已保留完成的字表" : "下載完成" }
            } catch { status = "操作未完成，原有字表仍可使用"; self.error = error.localizedDescription }
        }
    }
    func removeWithdrawnTables(_ selection: Set<String>) {
        removeTables(selection.intersection(withdrawnTables.map(\.id)))
    }
    func removeTables(_ selection: Set<String>) {
        guard !updating, !selection.isEmpty else { return }
        let withdrawn = selection.intersection(withdrawnTables.map(\.id))
        updating = true
        removing = true; tableProgress = 0
        status = "正在移除字表…"
        updateTask = Task {
            defer { updating = false; removing = false; updateTask = nil }
            do {
                installed = try await RecentDeletions.shared.removing(withdrawn, kind: .characters) { files in
                    try await self.tableStore.backupWithdrawn(individually: files)
                } delete: {
                    try await self.tableStore.remove(selected: selection) { fraction in
                        await MainActor.run { self.tableProgress = fraction }
                    }
                }
                try await refreshAfterTables()
                status = "移除完成"
            } catch { self.error = error.localizedDescription }
        }
    }
    func restoreWithdrawnTables(_ item: DeletedCollection, store: RecentDeletions) async throws {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        try await store.restoring(item, kind: .characters) { files in
            let tables = try await files.loadTables()
            self.installed = try await self.tableStore.restoreWithdrawn(tables, from: files.database)
        }
        try await refreshAfterTables()
    }
    func refreshAfterTables() async throws {
        generation += 1
        results = []; resultQuery = ""; resultCharacters = []; selectedResultCharacter = ""; hasMore = false; lastSearch = nil; searching = false
        // A cancelled download still commits its completed tables. Refresh that
        // committed state without inheriting the cancelled network task.
        languages = try await Task.detached { [repository] in
            try await repository.languages()
        }.value
        let availableLanguages = Set(languages)
        if let selection = selectedLanguages {
            selectLanguages(Set(selection.filter { availableLanguages.contains($0) }))
        } else if !languages.contains(language) { language = "" }
    }
    func selectLanguages(_ names: Set<String>) {
        guard selectedLanguageNames != names || selectedLanguages == nil else { return }
        selectedLanguages = names.sorted()
        language = ui("已選 \(names.count) 個語言點")
        selectionCache.save(names, for: "dictionary")
    }
    func restoreLanguageSelection() {
        if let saved = selectionCache.load("dictionary") { selectLanguages(saved.intersection(Set(languages))) }
    }
    func cancelDownload() { updateTask?.cancel(); status = "正在取消並保存已完成的字表…" }
    private(set) var availableTables = [TablePackage]()
    private(set) var withdrawnTables = [TablePackage]()
    private(set) var downloadStates = [String: TableDownloadState]()
    private(set) var tableLookup = [String: TablePackage]()
    private(set) var tableRevision = 0
    private var indexedInstalledTables: [TablePackage]?
    private var indexedCatalogTables: [TablePackage]?
    private func rebuildTableLookup() {
        let local = installed?.tables, online = catalog?.tables
        guard local != indexedInstalledTables || online != indexedCatalogTables else { return }
        indexedInstalledTables = local; indexedCatalogTables = online
        tableRevision += 1
        var lookup = [String: TablePackage]()
        for table in installed?.tables ?? [] { lookup[table.name] = table }
        for table in catalog?.tables ?? [] { lookup[table.name] = table }
        tableLookup = lookup
        var byID = Dictionary(uniqueKeysWithValues: (installed?.tables ?? []).map { ($0.id, $0) })
        var states = byID.mapValues { _ in TableDownloadState.downloaded }
        for table in catalog?.tables ?? [] {
            states[table.id] = byID[table.id].map { $0.sha256 == table.sha256 ? .downloaded : .update } ?? .missing
            byID[table.id] = table
        }
        // A missing catalog is not evidence that locally installed tables were withdrawn.
        let onlineIDs = online.map { Set($0.map(\.id)) }
        withdrawnTables = (local ?? []).filter { table in onlineIDs.map { !$0.contains(table.id) } ?? false }
            .sorted { $0.name < $1.name }
        downloadStates = states
        availableTables = byID.values.sorted { $0.name < $1.name }
    }
    func table(named name: String) -> TablePackage? { tableLookup[name] }
    func updateInstalledTables() async {
        guard !updating else { return }
        updating = true
        status = "正在檢查上游最新字表…"
        do { catalog = try await tableStore.catalog() }
        catch {
            updating = false
            status = "檢查失敗，現有資料仍可使用"
            self.error = error.localizedDescription
            return
        }
        updating = false
        guard let catalog else { return }
        let ids = Set(installed?.tables.map(\.id) ?? [])
        guard ids.isSubset(of: Set(catalog.tables.map(\.id))) else {
            error = "部分已下載字表已從上游目錄移除，請在資料頁確認選擇後再套用。"
            return
        }
        downloadTables(ids)
    }
    private var completeCharacterIndex = false
    private var characterGroupCache = [String: [CharacterReadingGroup]]()
    private var homophoneCache: [ReadingSlice]?
    private var savedMemberships = [ReadingContentKey: Set<UUID>]()
    func isSaved(_ reading: Reading) -> Bool {
        !notebook.selected.isEmpty && notebook.selected.isSubset(of: savedMemberships[ReadingContentKey(reading)] ?? [])
    }
    func characterGroups(_ character: String) -> [CharacterReadingGroup] {
        if let cached = characterGroupCache[character] { return cached }
        if completeCharacterIndex { return [] }
        let groups = CharacterResults.groups(results, character: character)
        characterGroupCache[character] = groups
        return groups
    }
    func homophoneGroups() -> [ReadingSlice] {
        if let homophoneCache { return homophoneCache }
        let values = PreparedDictionarySearch.groupPronunciations(results)
        homophoneCache = values
        return values
    }
    func restoreNotebook() throws {
        if FileManager.default.fileExists(atPath: favoritesURL.path) {
            notebook = try NotebookArchive.decode(Data(contentsOf: favoritesURL))
        }
    }
    @discardableResult private func changeNotebook(_ edit: (inout NotebookArchive) -> Void) -> Bool {
        var next = notebook
        edit(&next)
        do {
            try FileManager.default.createDirectory(at: favoritesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try RecentDeletions.shared.capture(before: notebook, after: next)
            try JSONEncoder().encode(next).write(to: favoritesURL, options: .atomic)
            notebook = next
            return true
        } catch { self.error = "收藏儲存失敗：\(error.localizedDescription)"; return false }
    }
    func memberships(_ reading: Reading) -> Set<UUID> { savedMemberships[ReadingContentKey(reading)] ?? [] }
    func assign(_ reading: Reading, to ids: Set<UUID>) {
        let targets = ids.intersection(notebook.books.map(\.id))
        changeNotebook { next in
            if let i = next.entries.firstIndex(where: { ReadingContentKey($0.reading) == ReadingContentKey(reading) }) {
                if targets.isEmpty { next.entries.remove(at: i) } else { next.entries[i].books = targets }
            } else if !targets.isEmpty { next.entries.append(SavedReading(reading: reading, books: targets)) }
        }
    }
    func save(_ reading: Reading, to targets: Set<UUID>? = nil) {
        let targets = (targets ?? notebook.selected).intersection(notebook.books.map(\.id))
        guard !targets.isEmpty else { error = "請先在生字本選擇或新建生字本"; return }
        if targets.isSubset(of: savedMemberships[ReadingContentKey(reading)] ?? []) { return }
        changeNotebook { next in
            if let i = next.entries.firstIndex(where: { ReadingContentKey($0.reading) == ReadingContentKey(reading) }) {
                next.entries[i].books = next.entries[i].membership.union(targets)
            } else { next.entries.append(SavedReading(reading: reading, books: targets)) }
        }
    }
    @discardableResult func setBookName(_ raw: String, id: UUID? = nil, selectNew: Bool = true) -> UUID? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !notebook.books.contains(where: { $0.id != id && $0.name == name }) else {
            error = "請輸入非空且未使用的生字本名稱"; return nil
        }
        let target = id ?? UUID()
        let saved = changeNotebook { next in
            if let i = next.books.firstIndex(where: { $0.id == target }) { next.books[i].name = name }
            else if id == nil {
                next.books.append(VocabularyBook(id: target, name: name))
                if selectNew { next.selected = [target] }
            }
        }
        return saved ? target : nil
    }
    func importNotebook(_ data: Data) throws {
        let incoming = try NotebookArchive.decode(data)
        guard changeNotebook({ $0.merge(incoming) }) else { throw DictionaryFailure(message: "生字本匯入儲存失敗") }
    }
    func selectBooks(_ ids: Set<UUID>) { changeNotebook { $0.selected = ids.intersection($0.books.map(\.id)) } }
    func deleteBooks(_ ids: Set<UUID>) { changeNotebook { $0.remove(ids) } }
    func duplicateBook(_ id: UUID) { changeNotebook { _ = $0.duplicate(id, suffix: ui("副本")) } }
    func addFavorites(_ ids: Set<UUID>, to book: UUID) {
        guard notebook.books.contains(where: { $0.id == book }) else { return }
        changeNotebook { next in
            for i in next.entries.indices where ids.contains(next.entries[i].id) {
                next.entries[i].books = next.entries[i].membership.union([book])
            }
        }
    }
    func setNote(_ note: String, for id: UUID) {
        changeNotebook { next in
            if let i = next.entries.firstIndex(where: { $0.id == id }) { next.entries[i].note = note }
        }
    }
    func removeVisibleFavorites(_ ids: Set<UUID>) {
        changeNotebook { next in
            for i in next.entries.indices where ids.contains(next.entries[i].id) {
                next.entries[i].books = next.entries[i].membership.subtracting(next.selected)
            }
            next.entries.removeAll { $0.membership.isEmpty }
        }
    }
    func deleteFavorites(_ offsets: IndexSet) { changeNotebook { $0.entries.remove(atOffsets: offsets) } }

}

// iOS 26 needs a stable native tab controller during page resets.
// Earlier navigation hosts must be replaced together with their page state.
private struct ResettableTabContent<Content: View>: View {
    let revision: String
    @ViewBuilder let content: () -> Content
    var body: some View { content().id(revision).background(NativeTabBarPalette().frame(width: 0, height: 0)) }
}

struct RootView: View {
    @AppStorage(IPAPlayback.preferenceKey) private var ipaPlaybackEnabled = IPAPlayback.defaultValue
    @EnvironmentObject var model: AppModel
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("uiLanguage") private var uiLanguage = "hant"
    @AppStorage("glyphStandard") private var glyphStandard = ""
    @AppStorage(AppTypography.interfaceKey) private var fontSize = 17.0
    private var settingsIdentity: String { uiLanguage + glyphStandard + String(model.settingsRevision) }
    private var pageIdentity: String {
        if #available(iOS 26.0, *) { return settingsIdentity }
        return "page"
    }
    private var rootIdentity: String {
        if #available(iOS 26.0, *) { return "tabs" }
        return settingsIdentity
    }
    var body: some View {
        TabView(selection: $model.activeTab) {
            ResettableTabContent(revision: pageIdentity) { SearchView() }.tag(0).tabItem { Label { Text(ui("字典")) } icon: { Image(uiImage: DictionaryTabIcon.image) } }
            ResettableTabContent(revision: pageIdentity) { FavoritesView() }.tag(1).tabItem { Label(ui("生字本"), systemImage: "star") }
            ResettableTabContent(revision: pageIdentity) { DialectMapView() }.tag(2).tabItem { Label(ui("地圖"), systemImage: "map") }
            ResettableTabContent(revision: pageIdentity) { ToolsHomeView() }.tag(3).tabItem { Label(ui("工具"), systemImage: "wrench.and.screwdriver") }
            ResettableTabContent(revision: pageIdentity) { SettingsView(ipaPlaybackEnabled: $ipaPlaybackEnabled) }.tag(4).tabItem { Label(ui("設定"), systemImage: "gearshape") }
        }
        .environment(\.ipaPlaybackEnabled, ipaPlaybackEnabled)
        .onChange(of: ipaPlaybackEnabled) { _, enabled in
            if !enabled { IPAVoice.shared.stop() }
        }
        .environmentObject(model.languageSelection)
        .environmentObject(model.customPalette)
        .sheet(item: $model.tableDetail) { TableInfoView(table: $0) }
        .id(rootIdentity)
        .environment(\.locale, Locale(identifier: uiLanguage == "hans" ? "zh-Hans" : uiLanguage == "ja" ? "ja" : uiLanguage == "en" ? "en" : "zh-Hant"))
        .dynamicTypeSize(AppTypography.size(fontSize))
        .tint(AppAccent.color)
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        .onChange(of: model.activeTab) { IPAVoice.shared.cancelPlayback() }
        .onChange(of: model.updating) { _, busy in if !busy { model.checkTableGuidance() } }
        .onChange(of: model.error) { _, error in if error == nil { model.checkTableGuidance() } }
        .alert(ui(model.error == nil ? (model.tableGuidancePrompt?.title ?? "提示") : "提示"), isPresented: Binding(
            get: { model.error != nil || model.tableGuidancePrompt != nil },
            set: { if !$0 { model.error = nil; model.tableGuidancePrompt = nil } }
        )) {
            if model.error != nil {
                Button(ui("好")) { model.error = nil }
            } else if model.tableGuidancePrompt == .welcome {
                Button(ui("下載所有字表")) { Task { await model.downloadAllTables() } }
                Button(ui("取消"), role: .cancel) {}
            } else {
                Button(ui("前往字表下載")) { model.showTableDownloads() }
                Button(ui("取消"), role: .cancel) {}
            }
        } message: { Text(ui(model.error ?? model.tableGuidancePrompt?.message ?? "")) }
    }
}

struct ReadingView: View {
    @EnvironmentObject var model: AppModel
    let reading: Reading
    var showsPlayback = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { model.tableDetail = model.table(named: reading.language) } label: { LanguageBadge(name: reading.language, table: model.table(named: reading.language)) }.buttonStyle(.plain)
            PronunciationView(raw: reading.pronunciation, table: model.table(named: reading.language), showsPlayback: showsPlayback).font(.title3).foregroundStyle(.primary)
            SystemText(reading.characters).font(.title3)
            if !reading.displayNote.isEmpty { SystemText(reading.displayNote).font(.subheadline) }
        }.padding(.vertical, 6)
    }
}

struct SearchView: View {
    @Environment(\.colorScheme) private var appearanceScheme
    @AppStorage(CharacterSearchRange.preferenceKey) private var characterRange = ""
    @AppStorage("resultArrangement") private var arrangement = "list"
    @AppStorage("colorScheme") private var palette = "atlas"
    @FocusState private var searchFocused: Bool
    @EnvironmentObject private var selector: LanguageSelectionState
    @State private var reference: ReferencePage?

    @State private var resultHeaderPinned = false
    @State private var trackingIndex = false
    private func submitQuery() {
        searchFocused = false
        QueryHistory.record(model.query, mode: model.mode, namespace: "dictionary")
        Task { await model.search() }
    }

    @EnvironmentObject var model: AppModel
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.dictionaryWords { WordSearchScreen(map: false) }
                else { dictionaryBody }
            }.toolbar {
                ToolbarItem(placement: .topBarLeading) { WordModeButton(words: $model.dictionaryWords) }
            }
        }
    }

    @State private var filteredGrid: (revision: Int, matches: DictionaryPointMatches)?
    private var showingGrid: Bool { arrangement == "horizontal" || arrangement == "vertical" }
    private var displayedMatches: DictionaryPointMatches? {
        guard showingGrid else { return model.characterMatches }
        if let filteredGrid, filteredGrid.revision == model.resultRevision { return filteredGrid.matches }
        return model.resultCoverage?.all
    }
    private var hasMissingPoints: Bool { displayedMatches?.missing.isEmpty == false }
    private func updateGridMatches(revision: Int, languages: [String]?) {
        guard showingGrid, revision == model.resultRevision, let coverage = model.resultCoverage else { return }
        filteredGrid = languages.map {
            (revision: revision, matches: DictionaryPointMatches(scope: coverage.names, hits: Set($0)))
        }
    }

    @State private var phonetics = PhoneticOutput()
    @State private var sorter = PhoneticSorter()
    private var phoneticKey: PhoneticKey? {
        guard arrangement == "initial" || arrangement == "final", !model.resultQuery.isEmpty else { return nil }
        return PhoneticKey(revision: model.resultRevision, tables: model.tableRevision,
                           character: model.selectedResultCharacter, initial: arrangement == "initial")
    }
    @MainActor private func arrange(_ key: PhoneticKey?) async {
        guard let key else { phonetics = PhoneticOutput(); sorter = PhoneticSorter(); return }
        guard phonetics.key != key else { return }
        do {
            let output: PhoneticOutput
            if model.resultMode == .pronunciation {
                output = try await sorter.output(model.results, tables: model.availableTables, key: key)
            } else {
                output = try await sorter.output(groups: model.characterGroups(key.character), tables: model.availableTables, key: key)
            }
            guard !Task.isCancelled, key == phoneticKey else { return }
            // Menu transitions must not animate thousands of inserted List rows.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { phonetics = output }
        } catch {
            if !Task.isCancelled && key == phoneticKey { phonetics = PhoneticOutput(key: key, failure: error.localizedDescription) }
        }
    }
    private var dictionaryControls: some View {
        // Use the map's spacing once, without List insets between controls.
        VStack(spacing: 8) {
            LookupModes(mode: $model.mode)
            HStack {
                TextField(model.mode.prompt, text: $model.query).queryInputBox()
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($searchFocused).onSubmit { submitQuery() }
                ReadingMarkerHelpButton()
                QueryButton { submitQuery() }
            }.queryHistoryAnchor("dictionary")
            LanguageSelectionPanel(tables: model.installed?.tables ?? [],
                                   names: Binding(get: { model.selectedLanguageNames }, set: { model.selectLanguages($0) }),
                                   state: selector, entryID: "dictionaryLanguageSelection", finished: {
                if !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { submitQuery() }
            }, floatsOverResults: true)
            if let matches = displayedMatches {
                Text(ui("查詢到 \(matches.count) 個語言點的結果"))
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("dictionaryResultCount")
            }
        }
    }

    @ViewBuilder private func resultIndex(_ proxy: ScrollViewProxy, height: CGFloat) -> some View {
        if let key = phoneticKey, phonetics.key == key, !searchFocused,
           hasMissingPoints || (!phonetics.groups.isEmpty && !model.resultCharacters.isEmpty) {
            let missingTitle = hasMissingPoints ? ui("未查到") : nil
            let indexCount = phonetics.groups.count + (missingTitle == nil ? 0 : 1)
            PhoneticIndex(groups: phonetics.groups, pinned: resultHeaderPinned, tracking: $trackingIndex,
                          missingTitle: missingTitle) { title in
                // Keep the first group close to the sticky picker so that
                // jumping back up never reveals the query controls.
                proxy.scrollTo(PhoneticAnchor(title: title), anchor: UnitPoint(x: 0.5, y: 0.08))
            }
            .frame(width: missingTitle == nil ? 30 : 54, height: min(max(0, height - 140), CGFloat(indexCount) * 16 + 20))
            .onDisappear { trackingIndex = false }
            .id(key.initial)
        }
    }

    private var dictionaryBody: some View {
            GeometryReader { viewport in
            ScrollViewReader { proxy in
            List {
                Group {
                Section {
                    dictionaryControls
                }
                if model.searching { ProgressView(ui("查詢中…")) }
                if model.updating { ProgressView(ui(model.status)) }
                else if model.installed?.tables.isEmpty != false {
                    ContentUnavailableView(ui("先選擇字表"), systemImage: "arrow.down.circle", description: Text(ui("前往「設定 → 字表下載」恢復所需字表，或手動檢查上游更新。")))
                } else if model.results.isEmpty && model.resultCoverage == nil && !model.searching {
                    SystemText(ui("輸入查詢內容；若沒有結果，可切換語言或使用原始字形／讀音。"))
                }
                resultsSection(viewport: viewport.frame(in: .global))
                }.listRowSeparator(.hidden).listSectionSeparator(.hidden)
            }.appPageStyle()
            .listStyle(.plain)
            .overlay(alignment: .trailing) {
                resultIndex(proxy, height: viewport.size.height)
            }
            }
            .task(id: phoneticKey) { [key = phoneticKey] in await arrange(key) }
            .languageMenuOverlay(expanded: $selector.expanded)
            .onChange(of: selector.expanded) { _, open in if open { searchFocused = false } }
            .queryHistoryOverlay("dictionary", presented: Binding(get: { searchFocused }, set: { searchFocused = $0 })) { entry in
                model.query = entry.query; model.mode = SearchMode(rawValue: entry.mode) ?? .character; submitQuery()
            }
            .toolbarBackground(Color(uiColor: resultHeaderPinned ? AppTheme.pinnedHeader : AppTheme.navigation), for: .navigationBar)
            .toolbarBackground(resultHeaderPinned ? .visible : .automatic, for: .navigationBar)
            .toolbarColorScheme(resultHeaderPinned ? appearanceScheme : nil, for: .navigationBar)
            .onChange(of: showingGrid) { _, active in if !active { filteredGrid = nil } }
            .onChange(of: characterRange) { _, _ in
                guard !model.resultQuery.isEmpty, model.resultMode != .note else { return }
                Task { await model.search(queryOverride: model.resultQuery, modeOverride: model.resultMode) }
            }
            .navigationTitle(ui("漢字音典"))
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker(ui("排列"), selection: Binding(get: { arrangement }, set: { next in
                        var transaction = Transaction(animation: nil)
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { arrangement = next }
                    })) {
                        ForEach(ResultArrangementSettings.choices, id: \.0) { value, title in Text(ui(title)).tag(value) }
                    }
                } label: {
                    HStack(spacing: 2) { Text(" " + ui("排列")); Image(systemName: "chevron.up.chevron.down").font(.caption) }
                }.foregroundStyle(AppAccent.color).accessibilityIdentifier("resultArrangementMenu")
            }
            }
            .sheet(item: $reference) { CharacterReferenceDetail(page: $0) }
            }
    }
    @ViewBuilder private func resultsSection(viewport: CGRect) -> some View {
                if !model.resultQuery.isEmpty {
                    let hasCharacters = model.resultMode == .character || model.resultMode == .note
                    let chars = model.resultCharacters
                    let current = model.selectedResultCharacter
                    Section {
                        if hasCharacters, !current.isEmpty {
                            CharacterReferenceHeader(character: current, show: { reference = $0 }, map: { model.openResultOnMap(current) })
                        }
                        if !model.resultQuery.isEmpty {
                            if arrangement == "initial" || arrangement == "final" {
                                if phonetics.key != phoneticKey { ProgressView() }
                                else if let failure = phonetics.failure { Text(failure) }
                                else if phonetics.items.isEmpty { Text(ui("沒有結果")) }
                                else {
                                    PhoneticResults(output: phonetics)
                                }
                            } else if showingGrid {
                                if !model.results.isEmpty {
                                    DictionaryResultTable(languagesAsRows: arrangement == "horizontal", viewportHeight: viewport.height,
                                                          onFilter: updateGridMatches)
                                }
                            } else if hasCharacters { CharacterResultsView(current: current).id(model.resultRevision) }
                            else { HomophoneResultsView().id(model.resultRevision) }
                        }
                        if model.hasMore {
                            Button(ui("載入更多（每次 100 筆）")) { Task { await model.search(more: true) } }.disabled(model.searching)
                        }
                        if let missing = displayedMatches?.missing, !missing.isEmpty {
                            Text(ui("未查到")).font(.headline)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .accessibilityIdentifier("dictionaryMissingTitle")
                                .id(PhoneticAnchor.missing)
                            MissingDictionaryPoints(names: missing)
                                .padding(.trailing, phoneticKey == nil ? 0 : 38)
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 4) {
                            if model.resultMode == .note { NoteVariantPicker(query: model.resultQuery) { variant in
                                searchFocused = false
                                Task { await model.search(queryOverride: variant, modeOverride: .note) }
                            } }
                            if hasCharacters {
                                HStack(spacing: 4) {
                                ScrollView(.horizontal) {
                                    LazyHStack {
                                        ForEach(chars, id: \.self) { char in
                                            Button { model.selectedResultCharacter = char } label: { GlyphChoiceText(char) }.buttonStyle(.bordered).tint(char == current ? AppAccent.color : .gray)
                                        }
                                    }
                                }.fixedSize(horizontal: false, vertical: true)
                                CharacterRangeButton()
                                }
                            }
                        }.textCase(nil).frame(maxWidth: .infinity, alignment: .leading)
                         .padding(.vertical, 4).background(Color(uiColor: AppTheme.navigation))
                         .background {
                             GeometryReader { geometry in
                                 let top = max(0, geometry.frame(in: .global).minY - viewport.minY)
                                 if top <= 16 { Color(uiColor: AppTheme.pinnedHeader).frame(width: viewport.width, height: top).offset(x: viewport.minX - geometry.frame(in: .global).minX, y: -top) }
                             }.allowsHitTesting(false)
                         }
                         // List hosts its pinned headers separately; use screen coordinates across those hosts.
                         .onGeometryChange(for: Bool.self) { geometry in
                             geometry.frame(in: .global).minY <= viewport.minY + 16
                         } action: { resultHeaderPinned = $0 }
                         .onDisappear { resultHeaderPinned = false }
                         .zIndex(1)
                    }
                }
    }

}

struct LanguageView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var filter = ""
    @State private var grouping: TableGrouping = .atlas
    var body: some View {
        NavigationStack {
            VStack {
                Picker(ui("分類方式"), selection: $grouping) {
                    ForEach(TableGrouping.allCases) { Text(ui($0.displayName)).tag($0) }
                }.pickerStyle(.menu).padding(.horizontal)
                Button(ui("全部已下載語言")) { model.language = ""; model.selectedLanguages = nil; dismiss() }
                LanguageGroupList(tables: (model.installed?.tables ?? []).filter {
                    filter.isEmpty || ([$0.name, $0.fullName] + $0.atlas + $0.dictionary + $0.administrative).contains { InterfaceLanguage.matches($0, filter) }
                }, grouping: grouping, depth: 0) { names, title in model.language = title; model.selectedLanguages = names; dismiss() }
                if model.languages.isEmpty { Text(ui("尚未下載字表，請先到「字表」選擇字表。")).padding() }
            }.searchable(text: $filter, prompt: ui("搜尋語言或分區")).navigationTitle(ui("選擇語言"))
                .toolbar { Button(ui("完成")) { dismiss() } }
        }
    }
}

