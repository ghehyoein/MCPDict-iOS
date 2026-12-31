import Foundation

/// Publish marker values, identity and camera mode together. Never switch
/// cameras while the new layer is still being prepared.
struct MapLayer {
    let revision = UUID()
    var sourceProjection: UUID?
    var points = [DialectPoint]()
    var categories = [String]()
    var showsPatterns = false
}

/// One cache per map. Restore the previous query without reformatting all
/// its readings and notes. Retain at most one query and one tone index.
actor MapLayerCache {
    struct Order: Equatable {
        let revision: Int
        let kind: MapSearchKind
        let grouping: TableGrouping
        var schemes: CustomLanguageSchemes? = nil
    }
    struct Search: Equatable {
        let submission: UUID
        let character: String
        let formats: String
        let tone: String
        let pitch: String
        let notes: MapNoteMode
        var showUnmatched = MapVisibilityPreference.defaultValue
    }

    private var ranking: Order?
    private var order = [String]()
    private var rankByName = [String: Int]()
    private var needsRecolor = false
    private var tableColors = [String: String]()
    private var grouping: TableGrouping?
    private var custom = [String: String]()
    private var tones: MapToneIndex?
    private var previous: (key: Search, names: Set<String>, layer: MapLayer)?

    func clear() {
        ranking = nil
        order = []
        rankByName = [:]
        needsRecolor = false
        tableColors = [:]
        grouping = nil
        custom = [:]
        tones = nil
        previous = nil
    }

    func layer(input: MapProjection, tables: [TablePackage], orderKey: Order, names: Set<String>,
               search: Search, display: ToneMapDisplay?, options: MapToneOptions,
               comparing: String?) throws -> MapLayer {
        try Task.checkCancellation()
        if ranking != orderKey {
            let ranks = ResultOrdering.ranks(tables, grouping: orderKey.grouping, schemes: orderKey.schemes)
            // A custom scheme may rank only a subset of a submitted search.
            // Keep every remaining point when restoring the original results.
            let sorted = input.tableByName.keys.sorted {
                let lhs = ranks[$0] ?? Int.max, rhs = ranks[$1] ?? Int.max
                return lhs == rhs ? $0 < $1 : lhs < rhs
            }
            try Task.checkCancellation()
            clear()
            ranking = orderKey
            order = sorted
            rankByName = Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($0.element, $0.offset) })
        }
        if grouping != input.colorGrouping || custom != input.colors {
            tableColors = input.colors
            grouping = input.colorGrouping
            custom = input.colors
            needsRecolor = true
        }
        let normal = display == nil && comparing == nil
        if normal, let previous, previous.key == search, previous.names == names {
            guard needsRecolor else { return previous.layer }
            var points = previous.layer.points
            for i in points.indices {
                try Task.checkCancellation()
                let name = points[i].name
                if let table = input.tableByName[name], let point = DialectPoint.make(table, grouping: input.colorGrouping,
                                                                                       overrideColor: tableColors[name]) {
                    points[i].color = point.color
                    tableColors[name] = point.color
                }
            }
            let updated = MapLayer(points: points)
            self.previous = (search, names, updated)
            needsRecolor = false
            return updated
        }
        let selected: [String]
        if names.count < order.count / 8 {
            selected = names.compactMap { rankByName[$0] }.sorted().map { order[$0] }
        } else {
            selected = order.filter { names.contains($0) }
        }
        for name in selected where tableColors[name] == nil {
            try Task.checkCancellation()
            if let table = input.tableByName[name], let point = DialectPoint.make(table, grouping: input.colorGrouping) {
                tableColors[name] = point.color
            }
        }
        var projection = input
        projection.colors = tableColors
        if normal {
            let layer = MapLayer(points: try projection.project(selected, showUnmatched: search.showUnmatched))
            try Task.checkCancellation()
            previous = (search, names, layer)
            needsRecolor = false
            return layer
        }
        let index: MapToneIndex
        if let tones, tones.names == selected, display == nil || tones.includesPatterns {
            index = tones
        } else {
            index = try MapToneIndex(names: selected, tables: input.tableByName, includePatterns: display != nil)
            tones = index
        }
        var resolved = display ?? ToneMapDisplay()
        resolved.focus = resolved.selection(in: index.categories)
        let category: String? = resolved.mode == .category ? resolved.focus : comparing
        let projected = try projection.project(selected, pitches: category.map { index.values(for: $0) },
                                               patterns: display == nil ? nil : index.patterns,
                                               display: resolved, options: options)
        return MapLayer(points: projected, categories: index.categories, showsPatterns: display != nil)
    }
}
