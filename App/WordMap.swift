import SwiftUI

extension WordMatches {
    func mapPoints(in directory: WordDirectory, selected: Set<String>?, showUnmatched: Bool,
                   grouping: TableGrouping, colors: [String: String]) -> [DialectPoint] {
        directory.packages.compactMap { table in
            let name = table.name
            guard selected?.contains(name) ?? true else { return nil }
            let count = counts[name] ?? 0
            guard count > 0 || showUnmatched,
                  var point = DialectPoint.make(table, grouping: grouping, overrideColor: colors[name]) else { return nil }
            if count > 0 {
                point.reading = String(count)
                if let notes = mapNotes[name] { point.reading += "\n" + notes }
                point.opensReading = true
            }
            return point
        }
    }
}

/// Shared by the map tab and the exact-head map pushed from word results.
/// The submitted query owns the scope, independently of edits to the selector.
struct WordMap: View {
    let query: WordQuery
    let directory: WordDirectory
    var endEditing: () -> Void = {}
    @EnvironmentObject private var customPalette: CustomPalette
    @ObservedObject private var library = WordLibrary.shared
    @AppStorage("colorScheme") private var palette = "atlas"
    @AppStorage("baseMapStyle") private var style = "standard"
    @AppStorage(AppTypography.mapKey) private var size = 16.0
    @AppStorage(AppTypography.readingKey) private var readingSize = 16.0
    @AppStorage("mapCharacterNotes") private var noteMode: MapNoteMode = .onTap
    @AppStorage(MapVisibilityPreference.key) private var showUnmatched = MapVisibilityPreference.defaultValue
    @State private var editingDisplay = false
    @State private var selected: TablePackage?
    @State private var inspecting: TablePackage?
    @State private var center = TableLocation(longitude: 108, latitude: 34)
    @State private var fit = 0
    @State private var fitMatches = true
    @State private var matches = WordMatches()
    @State private var loaded: Request?
    @State private var failure: String?

    private struct Request: Equatable {
        let query: WordQuery
        let revision: UUID
        let expanded: Bool
    }
    private var request: Request {
        Request(query: query, revision: library.revision,
                expanded: noteMode == .always && (!query.text.isEmpty || query.exact != nil))
    }

    var body: some View {
        let current = request
        let ready = loaded?.query == query && loaded?.revision == current.revision
        let points = ready ? matches.mapPoints(in: directory, selected: query.tables, showUnmatched: showUnmatched,
                                                grouping: palette == "dictionary" ? .dictionary : .atlas,
                                                colors: customPalette.colors) : []
        content(points, ready: ready)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                MapToolbar(style: $style, center: points.isEmpty ? nil : center, busy: library.busy,
                           openSettings: { editingDisplay = true }, closeSelection: closeSelection,
                           updateCatalog: { Task { await library.refresh() } },
                           overview: { fitMatches = false; fit += 1 })
            }
            .task(id: current) { await load(current) }
            .sheet(isPresented: $editingDisplay) {
                MapDisplaySettings(notes: $noteMode, showUnmatched: $showUnmatched)
            }
            .sheet(item: $selected) { WordDetail(table: $0, directory: directory) }
            .sheet(item: $inspecting) { table in
                NavigationStack {
                    CompleteWords(query: forPoint(table.name), title: table.name)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(ui("完成")) { inspecting = nil }
                            }
                        }
                }
            }
            .alert(ui("提示"), isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
                Button(ui("好")) { library.error = nil }
            } message: { Text(library.error ?? "") }
    }

    @ViewBuilder private func content(_ points: [DialectPoint], ready: Bool) -> some View {
        if directory.packages.isEmpty {
            ContentUnavailableView(ui("尚未下載詞表"), systemImage: "text.book.closed")
        } else if let failure {
            Text(failure)
        } else if !ready {
            ProgressView()
        } else if points.isEmpty {
            Text(ui(matches.total == 0 ? "沒有結果" : "當前結果沒有可用的地圖座標。"))
        } else {
            NativeDialectMap(points: points, fit: fit, fontSize: min(25, max(5, size)),
                             readingSize: min(25, max(5, readingSize)), mapStyle: style,
                             fitMatches: fitMatches, centerChanged: { center = $0 },
                             inspect: { inspecting = directory.byName[$0] },
                             choose: { selected = directory.byName[$0] })
        }
    }

    private func closeSelection() {
        endEditing()
        library.selector.expanded = false
    }

    private func forPoint(_ name: String) -> WordQuery {
        var scoped = query
        scoped.tables = [name]
        return scoped
    }

    private func load(_ current: Request) async {
        failure = nil
        guard !directory.packages.isEmpty else { loaded = nil; return }
        do {
            if library.progress != nil { try await Task.sleep(for: .milliseconds(600)) }
            let result = try await WordStore.shared.search(current.query, limit: 0, includeMapNotes: current.expanded)
            try Task.checkCancellation()
            // Changing the annotation display must not move an already panned map.
            if loaded?.query != current.query || loaded?.revision != current.revision {
                fitMatches = true
                fit += 1
            }
            matches = result
            loaded = current
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}
