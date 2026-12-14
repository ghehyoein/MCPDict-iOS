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

// One bounded cache for the current result. Switching between initial and final
// reuses the same syllable analysis. No JS or sorting on the main actor.
actor PhoneticSorter {
    private struct Match: Decodable {
        let group, final, base, tone: String
    }
    private struct Bucket: Hashable {
        let title, base, tone: String
    }
    private var cachedKey: PhoneticKey?
    private var expanded = [(reading: Reading, match: Int)]()
    #if DEBUG
    var analyzedCount: Int { matches.count }
    #endif
    private var matches = [Match]()

    // Build jumping targets alongside the sorted results, off the main thread.
    // Each group's first row is addressable before its remaining rows appear.
    func output(_ rows: [Reading], tables: [TablePackage], key: PhoneticKey) throws -> PhoneticOutput {
        let items = try arrange(rows, tables: tables, key: key)
        var groups = [PhoneticOutput.Group]()
        for (i, item) in items.enumerated() {
            if i.isMultiple(of: 512) { try Task.checkCancellation() }
            guard let title = item.title else { continue }
            if !groups.isEmpty { groups[groups.count - 1].end = i }
            groups.append(.init(id: PhoneticAnchor(title: title), start: i, end: items.count))
        }
        // A jump to a distant group must not cause a preceding group's
        // onAppear to insert rows above the destination. Give List stable
        // identities for every block while keeping row creation lazy.
        var blocks = [PhoneticOutput.Group]()
        for group in groups {
            try Task.checkCancellation()
            blocks.append(.init(id: group.id, start: group.start, end: group.start + 1))
            for start in stride(from: group.start + 1, to: group.end, by: 8) {
                let id = PhoneticAnchor(title: group.id.title, offset: start - group.start)
                blocks.append(.init(id: id, start: start, end: min(start + 8, group.end)))
            }
        }
        return PhoneticOutput(groups: groups, blocks: blocks, key: key, items: items)
    }

    func arrange(_ rows: [Reading], tables: [TablePackage], key: PhoneticKey) throws -> [PhoneticOutput.Item] {
        try Task.checkCancellation()
        if cachedKey?.revision != key.revision || cachedKey?.character != key.character || cachedKey?.tables != key.tables {
            cachedKey = nil
            matches = []
            expanded = []
            guard !rows.isEmpty else { return [] }
            let context = try NativeAnalysisEngine.makeContext()
            var configs = [String: String]()
            for table in tables { configs[table.name] = table.metadata?["聲調"] ?? "" }
            // Rows arrive in language order. A repeated pronunciation has
            // identical analysis within one language, but not across dialects.
            // Retain every original row and note, sharing just the parse result.
            defer {
                if cachedKey == nil { expanded = []; matches = [] }
            }
            var unique = [(language: String, pronunciation: String)]()
            var positions = [String: Int]()
            var language: String?
            expanded.reserveCapacity(rows.count)
            for (i, row) in rows.enumerated() {
                if i.isMultiple(of: 256) { try Task.checkCancellation() }
                if language != row.language {
                    language = row.language
                    positions.removeAll(keepingCapacity: true)
                }
                let multiple = row.pronunciation.contains("\t")
                for part in multiple ? row.pronunciation.components(separatedBy: "\t") : [row.pronunciation] {
                    let index = positions[part] ?? unique.count
                    if index == unique.count {
                        positions[part] = index
                        unique.append((row.language, part))
                    }
                    let reading = multiple ? Reading(id: row.id, characters: row.characters, language: row.language,
                                                      pronunciation: part, note: row.note) : row
                    expanded.append((reading, index))
                }
            }
            matches.reserveCapacity(unique.count)
            for start in stride(from: 0, to: unique.count, by: 256) {
                try Task.checkCancellation()
                let batch = unique[start...].prefix(256)
                let parsed: [Match] = try autoreleasepool {
                    let languages = Set(batch.map(\.language)).map { name in
                        ["label": name, "formatKey": ReadingFormatEngine.key(for: name) ?? "", "toneConfig": configs[name] ?? ""]
                    }
                    let input: [String: Any] = ["kind": "arrangement", "byInitial": true, "dialects": languages,
                        "rows": batch.map { ["language": $0.language, "reading": $0.pronunciation] }]
                    let data = try NativeAnalysisEngine.evaluate(JSONSerialization.data(withJSONObject: input), in: context)
                    return try JSONDecoder().decode([Match].self, from: data)
                }
                guard parsed.count == batch.count else { throw DictionaryFailure(message: "Incomplete syllable analysis") }
                matches += parsed
            }
            cachedKey = key
        }
        try Task.checkCancellation()
        var groups = [Bucket: [Int]]()
        for (index, entry) in expanded.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            let match = matches[entry.match]
            let bucket = Bucket(title: key.initial ? match.group : match.final, base: match.base, tone: match.tone)
            groups[bucket, default: []].append(index)
        }
        let keys = groups.keys.sorted { ($0.title, $0.base, $0.tone) < ($1.title, $1.base, $1.tone) }
        var result = [PhoneticOutput.Item]()
        result.reserveCapacity(expanded.count)
        var previous: String?
        for bucket in keys {
            try Task.checkCancellation()
            guard let indices = groups[bucket] else { continue }
            for (offset, index) in indices.enumerated() {
                if offset.isMultiple(of: 512) { try Task.checkCancellation() }
                result.append(.init(id: index, reading: expanded[index].reading, title: bucket.title == previous ? nil : bucket.title,
                                    base: offset == 0 ? bucket.base : nil, tone: bucket.tone, count: indices.count))
                previous = bucket.title
            }
        }
        return result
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
                Text(title).font(.title3.bold()).frame(maxWidth: .infinity).accessibilityIdentifier("phoneticGroup")
                    .onTapGesture { IPAVoice.shared.play(IPARequest(title)) }
            }
            if let base = item.base {
                HStack {
                    SystemText(base, voice: IPARequest(base)).font(.headline)
                    Text(item.tone + " (\(item.count))").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button { model.tableDetail = table } label: {
                    LanguageBadge(name: reading.language, table: table)
                }.buttonStyle(.borderless)
                VStack(alignment: .leading) {
                    if model.resultMode == .pronunciation { SystemText(reading.characters) }
                    PronunciationView(raw: reading.pronunciation, table: table, wrapReadings: true)
                    if !reading.displayNote.isEmpty { SystemText(reading.displayNote, color: .secondaryLabel) }
                }
                Spacer()
                DictionaryReadingActions(reading: reading)
            }
        }.padding(.trailing, 26)
    }
}

// Sample only the labels on a crowded rail. Finger position still addresses
// the entire sorted sequence, including sections not rendered by List yet.
struct PhoneticIndex: View {
    let groups: [PhoneticOutput.Group]
    let jump: (String) -> Void
    @GestureState private var fingerY: CGFloat?
    @State private var expanded = false
    @State private var active: Int?
    @State private var focused = 0

    // Each displayed label is a stop at the centre of its slot. Interpolate
    // between stops so that dragging can also reach the omitted labels.
    static func position(_ fraction: CGFloat, slots: Int, count: Int) -> Int {
        let proportion = slots < 2 ? fraction : (fraction * CGFloat(slots) - 0.5) / CGFloat(slots - 1)
        return Int((min(1, max(0, proportion)) * CGFloat(max(0, count - 1))).rounded())
    }

    var body: some View {
        GeometryReader { geometry in
            let slots = min(groups.count, max(1, Int(geometry.size.height / 20)))
            let height = min(geometry.size.height, CGFloat(slots) * 26)
            VStack(spacing: 0) {
                ForEach(0..<slots, id: \.self) { i in
                    let index = Self.position((CGFloat(i) + 0.5) / CGFloat(slots), slots: slots, count: groups.count)
                    Text(label(index)).font(.system(size: 12, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.55)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .foregroundStyle(AppAccent.color)
            .frame(width: 38, height: height)
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .updating($fingerY) { value, y, _ in y = value.location.y }
                .onChanged { value in select(value.location.y, height: height, slots: slots) }
                .onEnded { value in
                    select(value.location.y, height: height, slots: slots)
                    active = nil
                })
            .onChange(of: fingerY != nil) { _, touching in
                if !touching { active = nil; expanded = false }
            }
            .task(id: fingerY != nil) {
                guard fingerY != nil else { return }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                if !Task.isCancelled { expanded = true }
            }
            .overlay(alignment: .trailing) {
                if let y = fingerY, let active, groups.indices.contains(active) {
                    let limit = max(0, geometry.size.height / 2 - (expanded ? 58 : 32))
                    VStack(spacing: 4) {
                        if expanded { neighbor(active - 1) }
                        Text(label(active)).font(.title.bold()).foregroundStyle(AppAccent.color)
                        if expanded { neighbor(active + 1) }
                    }
                    .fixedSize().padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .offset(x: -48, y: min(limit, max(-limit, y - height / 2)))
                    .allowsHitTesting(false)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("phoneticIndex")
            .accessibilityLabel(ui("快速索引"))
            .accessibilityValue(label(min(focused, groups.count - 1)))
            .accessibilityAdjustableAction { direction in
                let next = direction == .increment ? focused + 1 : focused - 1
                focused = min(groups.count - 1, max(0, next))
                jump(groups[focused].id.title)
            }
            .frame(maxHeight: .infinity)
        }.frame(width: 38).padding(.vertical, 12)
    }

    private func select(_ y: CGFloat, height: CGFloat, slots: Int) {
        let index = Self.position(y / max(1, height), slots: slots, count: groups.count)
        guard groups.indices.contains(index), active != index else { return }
        active = index
        focused = index
        jump(groups[index].id.title)
    }

    private func neighbor(_ index: Int) -> some View {
        Text(groups.indices.contains(index) ? label(index) : " ")
            .font(.subheadline).foregroundStyle(.secondary)
    }

    private func label(_ index: Int) -> String {
        let title = groups[index].id.title
        return title.isEmpty ? "∅" : title
    }
}
