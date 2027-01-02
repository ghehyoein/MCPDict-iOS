import SwiftUI
import JavaScriptCore

struct PhoneticKey: Equatable {
    let revision, tables: Int
    let character: String
    let initial: Bool
}

struct PhoneticAnchor: Hashable {
    let title: String
    var offset = 0
    static let missing = PhoneticAnchor(title: "\u{0}missing")
}

struct PhoneticOutput {
    struct Group: Identifiable {
        let id: PhoneticAnchor
        let start: Int
        var end: Int
    }
    var groups = [Group]()
    var blocks = [Group]()

    struct Item: Identifiable {
        let id: Int
        let reading: Reading
        let title: String?
        let base: String?
        let tone: String
        let count: Int
    }
    var key: PhoneticKey?
    var items = [Item]()
    var failure: String?
}

// Front to back in the IPA chart. Strip tie bars, aspiration and other
// modifiers for ranking only. The original, distinct IPA headings survive.
enum InitialPlace: Int {
    case zero, bilabial, labiodental, linguolabial, dental, alveolar, postalveolar,
         retroflex, alveolopalatal, palatal, velar, uvular, pharyngeal, glottal,
         other, unidentified

    static func rank(_ title: String, initial: Bool) -> (Int, String) {
        (initial ? of(title).rawValue : 0, title)
    }

    static func of(_ title: String) -> Self {
        // UIKit preserves the first and last labels when it compresses the
        // section index. Put the zero onset at the first addressable stop.
        if title == "∅" { return .zero }
        if title == "未識別" || title == "—" { return .unidentified }
        var base = ""
        onset: for ch in title.decomposedStringWithCanonicalMapping.unicodeScalars {
            switch ch {
            case " ", "·": break onset
            case "\u{032A}": return .dental
            case "\u{033C}": return .linguolabial
            default:
                switch ch.properties.generalCategory {
                case .nonspacingMark, .spacingMark, .enclosingMark, .modifierLetter: continue
                default: base.unicodeScalars.append(ch)
                }
            }
        }
        switch base.first {
        case "p", "b":
            return base.hasPrefix("pf") || base.hasPrefix("bv") ? .labiodental : .bilabial
        case "m", "ɸ", "β", "ɓ", "ʙ": return .bilabial
        case "f", "v", "ɱ", "ʋ", "ⱱ": return .labiodental
        case "θ", "ð", "ǀ": return .dental
        case "t", "d":
            switch base.dropFirst().first {
            case "θ", "ð": return .dental
            case "ʃ", "ʒ": return .postalveolar
            case "ʂ", "ʐ", "ɹ", "ɻ": return .retroflex
            case "ɕ", "ʑ": return .alveolopalatal
            default: return .alveolar
            }
        case "s", "z", "ʦ", "ʣ", "n", "l", "r", "ɾ", "ɹ", "ɬ", "ɮ", "ɗ", "ǃ", "ǁ": return .alveolar
        case "ʃ", "ʒ", "ʧ", "ʤ": return .postalveolar
        case "ʈ", "ɖ", "ʂ", "ʐ", "ɳ", "ɭ", "ɻ", "ɽ", "ᶑ": return .retroflex
        case "ɕ", "ʑ", "ʨ", "ʥ", "ȵ", "ȶ", "ȡ", "ȴ": return .alveolopalatal
        case "c", "ɟ", "ç", "ʝ", "ɲ", "ʎ", "ʄ", "j", "ɥ", "ǂ": return .palatal
        case "k", "g", "ɡ", "ŋ", "x", "ɣ", "ɰ", "ɫ", "ɠ", "w", "ʍ": return .velar
        case "q", "ɢ", "ɴ", "χ", "ʁ", "ʀ", "ʛ": return .uvular
        case "ħ", "ʕ", "ʡ", "ʜ", "ʢ": return .pharyngeal
        case "ʔ", "h", "ɦ": return .glottal
        default: return .other
        }
    }
}

// One bounded cache for the current result. Switching between initial and final
// reuses the same syllable analysis. No JS or sorting on the main actor.
actor PhoneticSorter {
    private struct Configuration: Hashable {
        let format, tones: String
    }
    private struct ParseKey: Hashable {
        let configuration: Int
        let sound: String
    }
    private struct Match {
        let group, final, base, tone, toneCode: String
    }
    private struct Bucket: Hashable {
        let title, base, tone: String
    }
    private struct Analysis {
        var expanded = [(reading: Reading, match: Int)]()
        var matches = [Match]()
    }
    private var cache: (key: PhoneticKey, analysis: Analysis)?
    #if DEBUG
    var analyzedCount: Int { cache?.analysis.matches.count ?? 0 }
    #endif

    func output(groups: [CharacterReadingGroup], tables: [TablePackage], key: PhoneticKey) throws -> PhoneticOutput {
        // Flatten only on a cache miss, on the sorter actor rather than the UI.
        var rows = [Reading]()
        if cachedAnalysis(key) == nil {
            rows.reserveCapacity(groups.count)
            for (i, group) in groups.enumerated() {
                if i.isMultiple(of: 256) { try Task.checkCancellation() }
                rows.append(contentsOf: group.readings)
            }
        }
        return try output(rows, tables: tables, key: key)
    }

    private func cachedAnalysis(_ key: PhoneticKey) -> Analysis? {
        guard let cache, cache.key.revision == key.revision, cache.key.character == key.character,
              cache.key.tables == key.tables else { return nil }
        return cache.analysis
    }

    // Build jumping targets alongside the sorted results, off the main thread.
    // Each group's first row is addressable before its remaining rows appear.
    func output(_ rows: [Reading], tables: [TablePackage], key: PhoneticKey) throws -> PhoneticOutput {
        var result = try ordered(rows, tables: tables, key: key)
        // A jump to a distant group must not cause a preceding group's
        // onAppear to insert rows above the destination. Give List stable
        // identities for every block while keeping row creation lazy.
        let blockSize = result.items.count <= 20_000 ? 3 : 8
        for group in result.groups {
            try Task.checkCancellation()
            result.blocks.append(.init(id: group.id, start: group.start, end: group.start + 1))
            for start in stride(from: group.start + 1, to: group.end, by: blockSize) {
                let id = PhoneticAnchor(title: group.id.title, offset: start - group.start)
                result.blocks.append(.init(id: id, start: start, end: min(start + blockSize, group.end)))
            }
        }
        return result
    }

    // A full language table uses the same parser but never the dictionary query cache.
    private func analyze(_ rows: [Reading], tables: [TablePackage]) throws -> Analysis {
        try Task.checkCancellation()
        var result = Analysis()
        if !rows.isEmpty {
            let context = try NativeAnalysisEngine.makeContext()
            var configs = [String: String]()
            for table in tables { configs[table.name] = table.metadata?["聲調"] ?? "" }
            // analysisParts uses only formatKey and toneConfig. Intern those
            // exact values, but always keep the source language, note and ID.
            var configurations = [Configuration: Int]()
            var configurationIDs = [String: Int]()
            var dialects = [[String: String]]()
            var unique = [ParseKey]()
            var positions = [ParseKey: Int]()
            result.expanded.reserveCapacity(rows.count)
            for (i, row) in rows.enumerated() {
                if i.isMultiple(of: 256) { try Task.checkCancellation() }
                let configuration: Int
                if let existing = configurationIDs[row.language] {
                    configuration = existing
                } else {
                    let config = Configuration(format: ReadingFormatEngine.key(for: row.language) ?? "",
                                               tones: configs[row.language] ?? "")
                    configuration = configurations[config] ?? dialects.count
                    if configuration == dialects.count {
                        configurations[config] = configuration
                        dialects.append(["label": String(configuration), "formatKey": config.format, "toneConfig": config.tones])
                    }
                    configurationIDs[row.language] = configuration
                }
                for reading in DictionaryPronunciations.alternatives(of: row) ?? [row] {
                    let parse = ParseKey(configuration: configuration, sound: reading.pronunciation)
                    let index = positions[parse] ?? unique.count
                    if index == unique.count {
                        positions[parse] = index
                        unique.append(parse)
                    }
                    result.expanded.append((reading, index))
                }
            }
            positions.removeAll()
            result.matches.reserveCapacity(unique.count)
            let analyze = context.objectForKeyedSubscript("nativeAnalysis")
            for start in stride(from: 0, to: unique.count, by: 256) {
                try Task.checkCancellation()
                let batch = unique[start...].prefix(256)
                try autoreleasepool {
                    let languages = Set(batch.map(\.configuration)).map { dialects[$0] }
                    let input: [String: Any] = ["kind": "arrangement", "byInitial": true, "dialects": languages,
                        "rows": batch.map { ["language": String($0.configuration), "reading": $0.sound] }]
                    // JavaScriptCore bridges Foundation containers directly.
                    guard let parsed = analyze?.call(withArguments: [input])?.toArray() as? [[String: Any]],
                          context.exception == nil, parsed.count == batch.count else {
                        throw DictionaryFailure(message: context.exception?.toString() ?? "Incomplete syllable analysis")
                    }
                    for (i, data) in parsed.enumerated() {
                        guard data["index"] as? Int == i, let initial = data["group"] as? String,
                              let final = data["final"] as? String, let base = data["base"] as? String,
                              let tone = data["tone"] as? String, let code = data["toneCode"] as? String else {
                            throw DictionaryFailure(message: "Invalid syllable analysis")
                        }
                        result.matches.append(Match(group: initial, final: final, base: base, tone: tone, toneCode: code))
                    }
                }
            }
        }
        return result
    }

    func homophones(_ rows: [Reading], table: TablePackage, target: Reading?) throws -> HomophoneTable {
        var builder = HomophoneTable.Builder(target: target)
        do {
            // Release the per-reading offsets before building the two indexes.
            let analysis = try analyze(rows, tables: [table])
            for (i, entry) in analysis.expanded.enumerated() {
                if i.isMultiple(of: 256) { try Task.checkCancellation() }
                let match = analysis.matches[entry.match]
                builder.add(entry.reading, initial: match.group, final: match.final,
                            base: match.base, tone: match.toneCode)
            }
        }
        return try builder.finish()
    }

    func arrange(_ rows: [Reading], tables: [TablePackage], key: PhoneticKey) throws -> [PhoneticOutput.Item] {
        try ordered(rows, tables: tables, key: key).items
    }

    private func ordered(_ rows: [Reading], tables: [TablePackage], key: PhoneticKey) throws -> PhoneticOutput {
        try Task.checkCancellation()
        let analysis: Analysis
        if let previous = cachedAnalysis(key) {
            analysis = previous
        } else {
            cache = nil
            analysis = try analyze(rows, tables: tables)
            cache = (key, analysis)
        }
        var groups = [Bucket: [Int]]()
        for (index, entry) in analysis.expanded.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            let match = analysis.matches[entry.match]
            let bucket = Bucket(title: key.initial ? match.group : match.final, base: match.base, tone: match.tone)
            groups[bucket, default: []].append(index)
        }
        // Rank only distinct headings. Keep base and tone as the secondary
        // order, and preserve source order within each bucket.
        let sections = Dictionary(grouping: groups.keys, by: \.title)
        let headings = sections.keys.map { title in
            InitialPlace.rank(title, initial: key.initial)
        }.sorted { $0 < $1 }
        var result = PhoneticOutput(key: key)
        result.items.reserveCapacity(analysis.expanded.count)
        result.groups.reserveCapacity(headings.count)
        for (_, title) in headings {
            try Task.checkCancellation()
            let start = result.items.count
            let buckets = (sections[title] ?? []).sorted { ($0.base, $0.tone) < ($1.base, $1.tone) }
            for bucket in buckets {
                guard let indices = groups[bucket] else { continue }
                for (offset, index) in indices.enumerated() {
                    if result.items.count.isMultiple(of: 512) { try Task.checkCancellation() }
                    result.items.append(.init(id: index, reading: analysis.expanded[index].reading,
                        title: result.items.count == start ? title : nil, base: offset == 0 ? bucket.base : nil,
                        tone: bucket.tone, count: indices.count))
                }
            }
            result.groups.append(.init(id: PhoneticAnchor(title: title), start: start, end: result.items.count))
        }
        return result
    }
}

// Keep the closures for the lazy blocks independent of SearchView state.
// Each row is read from the exact immutable snapshot that supplied its offsets.
struct PhoneticResults: View {
    let output: PhoneticOutput

    var body: some View {
        ForEach(output.blocks) { block in
            VStack(alignment: .leading, spacing: 20) {
                ForEach(output.items[block.start..<block.end]) { item in
                    PhoneticRow(item: item)
                }
            }
        }
    }
}

struct PhoneticRow: View {
    let item: PhoneticOutput.Item
    @EnvironmentObject private var model: AppModel
    var body: some View {
        let reading = item.reading
        let table = model.table(named: reading.language)
        VStack(alignment: .leading, spacing: 6) {
            if let title = item.title {
                Text(title).font(.title3.bold()).accessibilityIdentifier("phoneticGroup")
                    .frame(maxWidth: .infinity)
            }
            if let base = item.base {
                HStack {
                    SpokenText(base, voice: IPARequest(base)).font(.headline)
                    Text(item.tone + " (\(item.count))").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button { model.tableDetail = table } label: {
                    LanguageBadge(name: reading.language, table: table)
                }.buttonStyle(.borderless)
                VStack(alignment: .leading) {
                    if model.resultMode == .pronunciation { SystemText(reading.characters) }
                    PronunciationView(raw: reading.pronunciation, table: table, wrapReadings: true, showsPlayback: true,
                                      matching: model.resultMode == .pronunciation ? model.resultQuery : nil)
                    if !reading.displayNote.isEmpty { SystemText(reading.displayNote, color: .secondaryLabel) }
                }
                Spacer()
                DictionaryReadingActions(reading: reading)
            }
        }.padding(.trailing, model.characterMatches?.missing.isEmpty == false ? 42 : 26)
    }
}

// Host UIKit's section index over the lazy SwiftUI results. UIKit owns
// tracking, long presses, compression of crowded labels and accessibility.
// Only the section titles are mirrored, never the dictionary rows.
struct PhoneticIndex: UIViewRepresentable {
    let groups: [PhoneticOutput.Group]
    let pinned: Bool
    @Binding var tracking: Bool
    var missingTitle: String? = nil
    let jump: (String) -> Void

    final class IndexTable: UITableView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            return hit === self ? nil : hit
        }
    }

    // A long jump can temporarily recycle the sticky List header. Observe
    // contact without competing with UIKit's native index recognizer so
    // the control survives until the user lifts their finger.
    final class Contact: UIGestureRecognizer {
        var changed: ((Bool) -> Void)?
        var ended: ((CGFloat, CGFloat) -> Void)?
        private var startY: CGFloat?
        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            startY = touches.first?.location(in: view).y
            changed?(true)
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {}
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            if let view, let startY, let y = touches.first?.location(in: view).y, abs(y - startY) >= 4 {
                ended?(y - view.bounds.minY, view.bounds.height)
            }
            state = .failed
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
        override func reset() {
            super.reset()
            startY = nil
            changed?(false)
        }
    }

    @MainActor final class Coordinator: NSObject, UITableViewDataSource {
        var titles = [String]()
        var targets = [String]()
        var jump: (String) -> Void = { _ in }
        private let feedback = UISelectionFeedbackGenerator()
        private var last: Int?

        private var generation = 0

        func beginTracking() {
            generation += 1
            last = nil
            feedback.prepare()
        }

        // A very short flick can lift before UIKit delivers the last change.
        // Resolve the final slot after the current table callback returns.
        func finishDrag(y: CGFloat, height: CGFloat) {
            guard !targets.isEmpty, height > 0 else { return }
            let inset = min(10, height / 4)
            let fraction = min(1, max(0, (y - inset) / (height - 2 * inset)))
            let index = min(targets.count - 1, Int(fraction * CGFloat(targets.count)))
            let token = generation
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-fixture") { print("Index lift", y, height, index) }
            #endif
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.generation else { return }
                self.select(index)
            }
        }

        func numberOfSections(in tableView: UITableView) -> Int { targets.count }
        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }
        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "index") ?? UITableViewCell(style: .default, reuseIdentifier: "index")
            cell.backgroundColor = .clear
            cell.isUserInteractionEnabled = false
            cell.accessibilityElementsHidden = true
            return cell
        }
        func sectionIndexTitles(for tableView: UITableView) -> [String]? { titles }
        func tableView(_ tableView: UITableView, sectionForSectionIndexTitle title: String, at index: Int) -> Int {
            guard targets.indices.contains(index) else { return 0 }
            select(index)
            return index
        }
        private func select(_ index: Int) {
            guard targets.indices.contains(index), last != index else { return }
            last = index
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-fixture") { print("Index jump", index) }
            #endif
            feedback.selectionChanged()
            feedback.prepare()
            jump(targets[index])
        }
        func update(_ groups: [PhoneticOutput.Group], table: UITableView, missingTitle: String? = nil) {
            var values = groups.map { $0.id.title }
            if missingTitle != nil { values.append(PhoneticAnchor.missing.title) }
            guard targets != values || (missingTitle != nil && titles.last != missingTitle) else { return }
            generation += 1
            targets = values
            titles = groups.map { $0.id.title.isEmpty ? "∅" : $0.id.title }
            if let missingTitle { titles.append(missingTitle) }
            last = nil
            table.reloadData()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> IndexTable {
        let table = IndexTable(frame: .zero, style: .plain)
        table.backgroundColor = .clear
        table.sectionIndexBackgroundColor = .clear
        table.sectionIndexMinimumDisplayRowCount = 0
        table.sectionHeaderTopPadding = 0
        table.rowHeight = 1
        table.estimatedRowHeight = 0
        table.allowsSelection = false
        table.separatorStyle = .none
        table.showsVerticalScrollIndicator = false
        table.scrollsToTop = false
        table.bounces = false
        table.contentInsetAdjustmentBehavior = .never
        table.accessibilityLabel = ui("快速索引")
        table.dataSource = context.coordinator
        let contact = Contact(target: nil, action: nil)
        contact.cancelsTouchesInView = false
        contact.delaysTouchesEnded = false
        contact.changed = { [weak coordinator = context.coordinator, tracking = $tracking] active in
            if active { coordinator?.beginTracking() }
            tracking.wrappedValue = active
        }
        contact.ended = { [weak coordinator = context.coordinator] y, height in
            coordinator?.finishDrag(y: y, height: height)
        }
        table.addGestureRecognizer(contact)
        return table
    }
    func updateUIView(_ table: IndexTable, context: Context) {
        let visible = pinned || tracking
        table.isHidden = !visible
        table.isUserInteractionEnabled = visible
        table.accessibilityElementsHidden = !visible
        table.accessibilityIdentifier = visible ? "phoneticIndex" : nil
        table.sectionIndexColor = AppAccent.uiColor
        context.coordinator.jump = jump
        if visible { context.coordinator.update(groups, table: table, missingTitle: missingTitle) }
    }
}
