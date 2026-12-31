import SwiftUI

// County gazetteer layout: one row per initial/final, then numbered tones
// in source character order. The two indexes share their character buffers.
struct HomophoneTable {
    struct Word {
        let text, note: String
        let highlighted: Bool
    }
    struct Tone {
        let code: String
        var words: [Word]
    }
    struct Row: Identifiable {
        let id: PhoneticAnchor
        let label: String
        let tones: [Tone]
    }
    struct Order {
        var groups = [PhoneticOutput.Group]()
        var rows = [Row]()
        var target: PhoneticAnchor?
        var targetHasLongNote = false
    }
    let initials, finals: Order

    struct Builder {
        private struct Syllable: Hashable {
            let initial, final, base: String
        }
        private var syllables = [Syllable: [String: [Word]]]()
        private let glyphs, sounds: Set<String>
        private let target: Reading?
        private var best = 0
        private var location: (Syllable, String, Int)?

        init(target: Reading?) {
            glyphs = Set(target?.characters.split(whereSeparator: { $0.isWhitespace }).map(String.init) ?? [])
            sounds = Set(target.map { DictionaryPronunciations.expanded([$0]).map(\.pronunciation) } ?? [])
            self.target = target
        }

        mutating func add(_ reading: Reading, initial: String, final: String, base: String, tone: String) {
            let key = Syllable(initial: initial, final: final, base: base)
            let annotation = reading.displayNote
            for part in reading.characters.split(whereSeparator: { $0.isWhitespace }) {
                let text = String(part)
                let highlighted = glyphs.contains(text)
                if highlighted, let target, best < 4 {
                    // Map rows may have different IDs from SQLite. Prefer the
                    // sound and note, breaking ties with the tapped row's ID.
                    let priority: Int
                    if !sounds.contains(reading.pronunciation) { priority = 1 }
                    else if reading.note != target.note { priority = 2 }
                    else { priority = reading.id == target.id ? 4 : 3 }
                    if priority > best {
                        best = priority
                        location = (key, tone, syllables[key]?[tone]?.count ?? 0)
                    }
                }
                syllables[key, default: [:]][tone, default: []].append(
                    Word(text: text, note: annotation, highlighted: highlighted))
            }
        }

        func finish() throws -> HomophoneTable {
            struct Block {
                let syllable: Syllable
                let tones: [Tone]
                let hit: Bool
            }
            try Task.checkCancellation()
            // Both indexes use base order within a heading. Sort distinct
            // syllables once, before a long syllable becomes many blocks.
            let sorted = syllables.sorted {
                ($0.key.base, $0.key.initial, $0.key.final) < ($1.key.base, $1.key.initial, $1.key.final)
            }
            var blocks = [Block]()
            blocks.reserveCapacity(sorted.count)
            for (key, source) in sorted {
                try Task.checkCancellation()
                var tones = [Tone](), size = 0, hit = false
                let codes = source.keys.sorted {
                    let order = $0.compare($1, options: .numeric)
                    return order == .orderedSame ? $0 < $1 : order == .orderedAscending
                }
                for code in codes {
                    guard let words = source[code] else { continue }
                    for (position, word) in words.enumerated() {
                        // Bound text layout and keep a precise scroll target even
                        // when a single syllable has hundreds of long notes.
                        let length = word.text.utf16.count + word.note.utf16.count
                        if size > 0 && size + length > 120 {
                            try Task.checkCancellation()
                            blocks.append(Block(syllable: key, tones: tones, hit: hit))
                            tones = []; size = 0; hit = false
                        }
                        if let location, location.0 == key, location.1 == code, location.2 == position { hit = true }
                        if tones.last?.code != code { tones.append(Tone(code: code, words: [])) }
                        tones[tones.count - 1].words.append(word)
                        size += length
                    }
                }
                if !tones.isEmpty { blocks.append(Block(syllable: key, tones: tones, hit: hit)) }
            }

            func order(initial: Bool) throws -> Order {
                let sections = Dictionary(grouping: blocks) { initial ? $0.syllable.initial : $0.syllable.final }
                let headings = sections.keys.map { InitialPlace.rank($0, initial: initial) }.sorted { $0 < $1 }
                var output = Order()
                output.rows.reserveCapacity(blocks.count)
                output.groups.reserveCapacity(headings.count)
                for (_, title) in headings {
                    try Task.checkCancellation()
                    let start = output.rows.count
                    // Dictionary(grouping:) retains syllable and chunk order.
                    for block in sections[title] ?? [] {
                        if output.rows.count.isMultiple(of: 512) { try Task.checkCancellation() }
                        let id = PhoneticAnchor(title: title, offset: output.rows.count - start)
                        if block.hit {
                            output.target = id
                            output.targetHasLongNote = (block.tones.first?.words.first?.note.utf16.count ?? 0) > 120
                        }
                        let label = initial ? block.syllable.final : block.syllable.initial
                        output.rows.append(Row(id: id, label: label == "—" ? block.syllable.base : label, tones: block.tones))
                    }
                    output.groups.append(.init(id: PhoneticAnchor(title: title), start: start, end: output.rows.count))
                }
                return output
            }
            return try HomophoneTable(initials: order(initial: true), finals: order(initial: false))
        }
    }
}

struct HomophoneTableView: View {
    let table: TablePackage
    var target: Reading? = nil
    @EnvironmentObject private var model: AppModel
    @State private var initial = false
    @State private var data: HomophoneTable?
    @State private var failure: String?
    @State private var tracking = false

    var body: some View {
        VStack(spacing: 0) {
            Picker(ui("排列"), selection: $initial) {
                Text(ui("按韻母排列")).tag(false)
                Text(ui("按聲母排列")).tag(true)
            }.pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
            if let data {
                results(initial ? data.initials : data.finals).id(initial)
            } else if let failure {
                ContentUnavailableView {
                    Label(ui("同音字表"), systemImage: "text.book.closed")
                } description: { Text(failure) }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(table.name + " · " + ui("同音字表"))
        .navigationBarTitleDisplayMode(.inline)
        .appPageStyle()
        .task(id: model.tableRevision) {
            data = nil
            failure = nil
            guard model.installed?.tables.contains(where: { $0.name == table.name }) == true else {
                failure = ui("請先在「設定」的「字表下載」中下載此語言點的字表。")
                return
            }
            do {
                let current = model.table(named: table.name) ?? table
                let rows = try await model.repository.toolLanguageRows(current.name)
                let result = try await PhoneticSorter().homophones(rows, table: current, target: target)
                try Task.checkCancellation()
                if result.finals.rows.isEmpty { failure = ui("此字表沒有可顯示的讀音。") }
                else { data = result }
            } catch {
                if !Task.isCancelled { failure = ui(error.localizedDescription) }
            }
        }
    }

    private func results(_ order: HomophoneTable.Order) -> some View {
        ScrollViewReader { proxy in
            List {
                // Reserve PhoneticAnchor(title:offset: 0) for the first row.
                ForEach(order.groups, id: \.id.title) { group in
                    Section {
                        ForEach(order.rows[group.start..<group.end]) { row in
                            HomophoneRow(row: row)
                                .listRowInsets(EdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 42))
                                .listRowBackground(Color.clear)
                        }
                    } header: {
                        Text(group.id.title).font(.title3.bold()).textCase(nil)
                            .foregroundStyle(.primary).padding(.vertical, 6)
                            .frame(maxWidth: .infinity)
                            .background(Color(uiColor: AppTheme.inset))
                            .listRowInsets(EdgeInsets())
                            .accessibilityIdentifier("homophoneHeading")
                    }
                }
            }
            .listStyle(.plain).scrollIndicators(.hidden).appPageStyle()
            .overlay(alignment: .trailing) {
                GeometryReader { size in
                    PhoneticIndex(groups: order.groups, pinned: true, tracking: $tracking) { title in
                        proxy.scrollTo(PhoneticAnchor(title: title), anchor: UnitPoint(x: 0.5, y: 0.09))
                    }
                    .frame(width: 32, height: min(size.size.height, CGFloat(order.groups.count) * 16 + 20))
                    .frame(maxHeight: .infinity)
                }.frame(width: 32).padding(.trailing, 7)
            }
            .task {
                guard let target = order.target else { return }
                await Task.yield()
                if !Task.isCancelled { proxy.scrollTo(target, anchor: order.targetHasLongNote ? .top : .center) }
            }
        }
    }
}

private struct HomophoneRow: View {
    let row: HomophoneTable.Row
    @ScaledMetric private var size: CGFloat = 18

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SystemText(row.label, pointSize: size, weight: .medium)
                .frame(width: min(84, size * 2.9), alignment: .leading)
            SystemText(styledText: attributedText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var attributedText: NSAttributedString {
        let value = NSMutableAttributedString(string: "")
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        func append(_ text: String, _ scale: CGFloat, _ color: UIColor, _ weight: UIFont.Weight = .regular) {
            value.append(NSAttributedString(string: text, attributes: [
                .font: UIFont.systemFont(ofSize: size * scale, weight: weight),
                .foregroundColor: color, .paragraphStyle: paragraph
            ]))
        }
        for tone in row.tones {
            if value.length > 0 { append("　", 0.7, .secondaryLabel) }
            if !tone.code.isEmpty { append("[\(tone.code)]\u{2060}", 0.78, AppTheme.secondaryText, .medium) }
            for word in tone.words {
                append(word.text, 1, word.highlighted ? AppAccent.uiColor : AppTheme.text, word.highlighted ? .bold : .regular)
                if !word.note.isEmpty { append("〔" + word.note + "〕", 0.72, AppTheme.secondaryText) }
            }
        }
        return value
    }
}
