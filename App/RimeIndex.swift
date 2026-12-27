import Foundation

/// Locations identify source groups, including homographs in different readings.
struct RimeLocation: Hashable, Identifiable {
    let heading, section, row: Int
    var id: Self { self }
}

struct RimeIndex {
    struct Group: Decodable {
        let initial, caption, head: String
        let characters, notes: [String]
        let guangyun: GyGroup?
        // An empty list means unavailable, one entry applies to the group.
        // Distinct forms in the same group follow the source character order.
        let readings: [String]
        var commonReading: String? { readings.count == 1 ? readings.first : nil }

        func individualReading(at offset: Int) -> String? {
            guard readings.count > 1, readings.indices.contains(offset), !readings[offset].isEmpty else { return nil }
            return readings[offset]
        }

        fileprivate(set) var features: RimeFeatures

        init(_ group: GyGroup) {
            initial = group.initial
            caption = group.fanqie
            head = group.characters.first ?? ""
            characters = group.characters
            notes = group.notes
            guangyun = group
            readings = [group.reading]
            features = RimeFeatures(group.openness, group.division, group.subclass, group.tone)
            features.initial = initial
        }

        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            initial = try row.decode(String.self)
            caption = try row.decode(String.self)
            characters = try row.decode([String].self)
            notes = try row.decode([String].self)
            let title = try row.decode(String.self)
            head = title.isEmpty ? characters.first ?? "" : title
            guangyun = nil
            features = row.isAtEnd ? RimeFeatures() : try row.decode(RimeFeatures.self)
            readings = row.isAtEnd ? [] : try row.decode([String].self)
            guard readings.count <= 1 || readings.count == characters.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            features.initial = initial
        }
    }

    struct Section: Decodable {
        let label: String
        let toneLabel: String?
        private(set) var groups: [Group]
        var characters: [String] {
            var seen = Set<Data>()
            return groups.flatMap(\.characters).filter { seen.insert(Data($0.utf8)).inserted }
        }

        // Keep the source order of initials and of readings under each initial.
        init(label: String, groups: [Group], toneLabel: String? = nil) {
            self.toneLabel = toneLabel
            self.label = label
            let buckets = Dictionary(grouping: groups, by: \.initial)
            self.groups = GyIndex.ordered(groups.map(\.initial)).flatMap { buckets[$0] ?? [] }
        }
        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            let label = try row.decode(String.self)
            let groups = try row.decode([Group].self)
            let toneLabel = row.isAtEnd ? nil : try row.decode(String.self)
            self.init(label: label, groups: groups, toneLabel: toneLabel)
            // These columns have different meanings in the individual sources.
            switch decoder.userInfo[RimeIndex.bookKey] as? String {
            case "王力", "李方桂":
                for k in self.groups.indices {
                    let final = self.groups[k].caption
                    self.groups[k].features.final = final
                }
            case "鄭張尚芳":
                for k in self.groups.indices { self.groups[k].features.source = label }
            default: break
            }
        }
    }

    struct Heading: Decodable {
        let name: String
        let sections: [Section]

        init(name: String, sections: [Section]) {
            self.name = name
            self.sections = sections
        }
        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            name = try row.decode(String.self)
            sections = try row.decode([Section].self)
        }

        static func guangyun(_ groups: [GyGroup]) -> [Self] {
            let byShe = Dictionary(grouping: groups, by: \.she)
            var result = [Self]()
            for she in GyIndex.ordered(groups.map(\.she)) {
                let members = byShe[she] ?? []
                let byRhyme = Dictionary(grouping: members, by: \.rhyme)
                for rhyme in GyIndex.ordered(members.map(\.rhyme)) {
                    let entries = byRhyme[rhyme] ?? []
                    let byTitle = Dictionary(grouping: entries, by: \.title)
                    let sections = GyIndex.ordered(entries.map(\.title)).map { title in
                        let members = byTitle[title] ?? []
                        // Only ASCII digits number the heading. 陌 is itself a Unicode numeric character.
                        let end = title.lastIndex { $0.isASCII && $0.isNumber }
                        let suffix = end.map { String(title[title.index(after: $0)...]) } ?? ""
                        let tone = (members.first?.tone ?? "") + suffix
                        return Section(label: title, groups: members.map(Group.init), toneLabel: tone)
                    }
                    result.append(Self(name: rhyme, sections: sections))
                }
            }
            return result
        }
    }

    struct Directory: Identifiable {
        let title: String
        var indices: [Int]
        var id: Int { indices[0] }
    }

    let headings: [Heading]
    let book: String
    private(set) var directory = [Directory]()
    private(set) var traits = [Set<RimeFeatures>]()
    private(set) var choices = [RimeAxis: [String]]()
    // Compatibility ideographs can have distinct entries despite Swift String equality.
    private var reverse: [Data: [RimeLocation]] = [:]

    private static let bookKey = CodingUserInfoKey(rawValue: "rimeBook")!

    init(book: String) throws {
        self.book = book
        if book == "廣韻" {
            headings = Heading.guangyun(try GyIndex.loadGroups())
        } else {
            guard let url = Bundle.main.url(forResource: "rimes-" + book, withExtension: "json", subdirectory: "BundledTables")
            else { throw CocoaError(.fileNoSuchFile) }
            let decoder = JSONDecoder()
            decoder.userInfo[Self.bookKey] = book
            headings = try decoder.decode([Heading].self, from: Data(contentsOf: url))
        }
        guard !headings.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        var featureOrder = [RimeFeatures]()
        var seenFeatures = Set<RimeFeatures>()
        for (i, heading) in headings.enumerated() {
            try Task.checkCancellation()
            guard !heading.sections.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            var features = Set<RimeFeatures>()
            let title = parent(i)
            if directory.last?.title != title {
                directory.append(Directory(title: title, indices: [i]))
            } else {
                directory[directory.count - 1].indices.append(i)
            }
            for (j, section) in heading.sections.enumerated() {
                guard !section.groups.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                for (k, group) in section.groups.enumerated() {
                    guard !group.characters.isEmpty, group.notes.isEmpty || group.notes.count == group.characters.count
                    else { throw CocoaError(.fileReadCorruptFile) }
                    features.insert(group.features)
                    if seenFeatures.insert(group.features).inserted { featureOrder.append(group.features) }
                    let location = RimeLocation(heading: i, section: j, row: k)
                    for char in group.characters {
                        for key in Self.keys(char) {
                            if reverse[key]?.last != location { reverse[key, default: []].append(location) }
                        }
                    }
                }
            }
            traits.append(features)
        }
        for axis in RimeAxis.allCases {
            let values = GyIndex.ordered(featureOrder.map { $0[axis] })
            guard values.contains(where: { !$0.isEmpty }) else { continue }
            switch axis {
            case .initial, .final:
                choices[axis] = values.filter { !$0.isEmpty } + (values.contains("") ? [""] : [])
            default: choices[axis] = axis.sorted(Set(values))
            }
        }
    }

    static func keys(_ word: String) -> [Data] {
        var keys = [Data(word.utf8)]
        if word.contains("〈") || word.hasPrefix("｛") {
            for part in word.components(separatedBy: CharacterSet(charactersIn: "〈〉｛｝")) where !part.isEmpty {
                keys.append(Data(part.utf8))
            }
        }
        return keys
    }

    func parent(_ i: Int) -> String {
        let heading = headings[i]
        if let gy = heading.sections.first?.groups.first?.guangyun { return gy.she }
        return ""
    }

    func path(_ i: Int) -> String {
        book == "廣韻" ? parent(i) + " · " + headings[i].name : headings[i].name
    }

    subscript(_ location: RimeLocation) -> Group {
        headings[location.heading].sections[location.section].groups[location.row]
    }

    private func lookupKeys(_ word: String) -> [Data] {
        let exact = Data(word.utf8)
        if reverse[exact] != nil { return [exact] }
        guard word.count == 1 else { return [] }
        return CharacterVariants.pickerChoices(word).map { Data($0.utf8) }.filter { reverse[$0] != nil }
    }

    private func locations(for keys: [Data]) -> [RimeLocation] {
        if keys.count == 1 { return reverse[keys[0]] ?? [] }
        var seen = Set<RimeLocation>()
        return keys.flatMap { reverse[$0] ?? [] }.filter { seen.insert($0).inserted }
    }

    func readings(_ word: String) -> [RimeLocation] {
        locations(for: lookupKeys(word))
    }

    func lookupWord(_ word: String) -> RimeLookup {
        let keys = lookupKeys(word)
        let matches = locations(for: keys)
        let wanted = Set(keys)
        // Notes are paired by source row, including aliases such as 淞〈凇〉.
        let offsets = matches.map { location in
            let words = self[location].characters
            return words.indices.filter { Self.keys(words[$0]).contains(where: wanted.contains) }
        }
        return RimeLookup(word: word, matches: matches,
                          offsets: Dictionary(uniqueKeysWithValues: zip(matches, offsets)))
    }

    func matches(_ word: String) -> [Int] {
        Set(readings(word).map(\.heading)).sorted()
    }

    func locations(_ i: Int, initial: String = "") -> [RimeLocation] {
        var result = [RimeLocation]()
        for (j, section) in headings[i].sections.enumerated() {
            for (k, group) in section.groups.enumerated() where initial.isEmpty || initial == group.initial {
                result.append(RimeLocation(heading: i, section: j, row: k))
            }
        }
        return result
    }

    func matching(_ reading: GyGroup, fields: Set<GyField>) -> [RimeLocation] {
        var result = [RimeLocation]()
        for (i, heading) in headings.enumerated() {
            if fields.contains(.rhyme), heading.name != reading.rhyme { continue }
            if fields.contains(.she), parent(i) != reading.she { continue }
            for (j, section) in heading.sections.enumerated() {
                for (k, group) in section.groups.enumerated()
                    where group.guangyun?.matches(reading, fields: fields) == true {
                    result.append(RimeLocation(heading: i, section: j, row: k))
                }
            }
        }
        return result
    }
}
