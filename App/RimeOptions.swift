import Foundation

enum RimeAxis: String, CaseIterable, Codable {
    case openness = "呼", division = "等", tone = "聲調"
    case initial = "聲母", final = "韻母", source = "原表分組"

    func title(for book: String) -> String {
        if self == .openness && (book == "廣韻" || book == "平水韻") { return ui("開合") }
        if self == .tone && book == "蘇州評彈音韻" { return ui("調號") }
        return ui(rawValue)
    }

    private var order: [String] {
        switch self {
        case .initial, .final, .source: return []
        case .openness: return ["開", "齊", "合", "撮"]
        case .division: return ["一", "二", "三", "三A", "三B", "三C", "四"]
        case .tone: return ["平", "陰", "陽", "陰平", "陽平", "上", "陰上", "陽上",
                            "去", "陰去", "陽去", "入", "陰入", "陽入", "入作陽", "入作上", "入作去", "去作陽"]
        }
    }

    func sorted(_ values: Set<String>) -> [String] {
        let known = order
        return known.filter(values.contains) + values.subtracting(known).subtracting([""]).sorted()
            + (values.contains("") ? [""] : [])
    }
}

struct RimeFeatures: Hashable, Decodable {
    let openness, division, tone: String
    var initial = ""
    var final = ""
    var source = ""

    init(_ openness: String = "", _ division: String = "", _ subclass: String = "", _ tone: String = "") {
        self.openness = openness
        self.division = division + subclass
        self.tone = tone
    }

    init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        try self.init(row.decode(String.self), row.decode(String.self), row.decode(String.self), row.decode(String.self))
    }

    subscript(axis: RimeAxis) -> String {
        switch axis {
        case .openness: return openness
        case .division: return division
        case .tone: return tone
        case .initial: return initial
        case .final: return final
        case .source: return source
        }
    }
}

struct RimeOptions: Hashable, Codable {
    static func key(_ book: String) -> String { "rimeOptions." + book }

    var order = [RimeAxis]()
    var filters = [RimeAxis: Set<String>]()

    func accepts(_ features: RimeFeatures) -> Bool {
        filters.allSatisfy { $0.value.contains(features[$0.key]) }
    }

    mutating func toggle(_ value: String, for axis: RimeAxis) {
        var values = filters[axis] ?? []
        if !values.insert(value).inserted { values.remove(value) }
        filters[axis] = values.isEmpty ? nil : values
    }
}

struct RimeLookup: Identifiable {
    let word: String
    let matches: [RimeLocation]
    let offsets: [RimeLocation: [Int]]
    var id: Data { Data(word.utf8) }
}

extension RimeIndex {
    func lookup(_ input: String) throws -> [RimeLookup] {
        var seen = Set<Data>()
        var result = [RimeLookup]()
        for character in input where !character.isWhitespace && !character.isPunctuation {
            try Task.checkCancellation()
            let word = String(character)
            if seen.insert(Data(word.utf8)).inserted {
                result.append(lookupWord(word))
            }
        }
        return result
    }

    var sortableAxes: [RimeAxis] {
        RimeAxis.allCases.filter { (choices[$0]?.count ?? 0) > 1 }
    }

    func visibleHeadings(_ options: RimeOptions) -> Set<Int> {
        Set(headings.indices.filter { options.filters.isEmpty || traits[$0].contains(where: options.accepts) })
    }

    func restoredOptions(defaults: UserDefaults = .standard) -> RimeOptions {
        guard let data = defaults.data(forKey: RimeOptions.key(book)),
              let stored = try? JSONDecoder().decode(RimeOptions.self, from: data) else {
            switch book {
            case "中原音韻": return RimeOptions(order: [.tone, .openness])
            case "荆音韻彙": return RimeOptions(order: [.openness, .tone])
            case "王力", "李方桂": return RimeOptions(order: [.final, .initial])
            case "分韻撮要": return RimeOptions(order: [.tone, .initial])
            case "蘇州評彈音韻": return RimeOptions(order: [.tone])
            default: return RimeOptions()
            }
        }
        // Keep explicit source order and discard obsolete fields after data updates.
        var saved = RimeOptions()
        for axis in stored.order where sortableAxes.contains(axis) && !saved.order.contains(axis) {
            saved.order.append(axis)
        }
        for (axis, selection) in stored.filters {
            let valid = selection.intersection(choices[axis] ?? [])
            if !valid.isEmpty { saved.filters[axis] = valid }
        }
        return saved
    }

    // A section can contain several tones (Suzhou), and a tone can span
    // multiple sections (Zhongyuan). Read the tone of each matching row.

    func page(_ heading: Int, initial: String, options: RimeOptions, tone: String = "")
        -> (rows: [RimeLocation], initials: [String], tones: [String]) {
        var tones = [String]()
        var seenTones = Set<String>()
        var initials = [String]()
        var seen = Set<String>()
        var rows = [RimeLocation]()
        for (j, section) in headings[heading].sections.enumerated() {
            for (k, group) in section.groups.enumerated() where options.accepts(group.features) {
                let label = section.toneLabel ?? group.features.tone
                if !label.isEmpty, seenTones.insert(label).inserted { tones.append(label) }
                if !tone.isEmpty && label != tone { continue }
                if !group.initial.isEmpty, seen.insert(group.initial).inserted { initials.append(group.initial) }
                if initial.isEmpty || group.initial == initial {
                    rows.append(RimeLocation(heading: heading, section: j, row: k))
                }
            }
        }
        if headings[heading].sections.first?.toneLabel == nil {
            tones = RimeAxis.tone.sorted(seenTones)
        }
        return (ordered(rows, by: options.order), initials, tones)
    }

    func arranged(_ locations: [RimeLocation], options: RimeOptions) -> [RimeLocation] {
        let filtered = options.filters.isEmpty ? locations : locations.filter { options.accepts(self[$0].features) }
        return ordered(filtered, by: options.order)
    }

    private func ordered(_ rows: [RimeLocation], by order: [RimeAxis]) -> [RimeLocation] {
        guard rows.count > 1 else { return rows }
        // Stable passes preserve source order for identical feature combinations.
        return order.reversed().reduce(rows) { rows, axis in
            guard let values = choices[axis] else { return rows }
            let buckets = Dictionary(grouping: rows) { self[$0].features[axis] }
            if buckets.count == 1 { return rows }
            return values.flatMap { buckets[$0] ?? [] }
        }
    }
}
