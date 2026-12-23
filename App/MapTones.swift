import SwiftUI

enum MapNoteMode: String, CaseIterable {
    case hidden = "隱藏", onTap = "按點查看", always = "始終顯示"
}

struct MapTone: Identifiable, Equatable {
    let id: String
    let name: String
    let pitch: String

    static func inventory(_ table: TablePackage) -> [Self] {
        ToneDisplay.mapping(table).compactMap { key, fields -> MapTone? in
            guard fields.count >= 4 else { return nil }
            return MapTone(id: key, name: fields[3], pitch: fields[0])
        }.sorted { $0.id.compare($1.id, options: .numeric) == .orderedAscending }
    }

    static func keys(in reading: String) -> [String] {
        let text = reading as NSString
        return ToneDisplay.tokenRegex.matches(in: reading, range: NSRange(location: 0, length: text.length))
            .map { text.substring(with: $0.range) }
    }

    // Only a single five-level contour can be plotted without interpreting source notation.
    static func levels(_ pitch: String) -> [Int] {
        guard !pitch.isEmpty, pitch.utf8.allSatisfy({ (49...53).contains($0) }) else { return [] }
        let values = pitch.utf8.map { Int($0) - 48 }
        return values.count == 1 ? values + values : values
    }

    static func path(_ levels: [Int], in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        guard levels.count > 1 else { return path }
        for (i, level) in levels.enumerated() {
            let position = CGPoint(x: rect.minX + rect.width * CGFloat(i) / CGFloat(levels.count - 1),
                                   y: rect.maxY - rect.height * CGFloat(level - 1) / 4)
            if i == 0 { path.move(to: position) } else { path.addLine(to: position) }
        }
        return path
    }
}

// Scoped to one comparison session. Never infer a category from a shared pitch or number.
struct MapToneIndex {
    let names: [String]
    private(set) var categories = [String]()
    private var pitches = [String: [String: String]]()

    private(set) var patterns = [String: MapTonePattern]()

    init(names: [String], tables: [String: TablePackage], includePatterns: Bool = false) throws {
        self.names = names
        for name in names {
            try Task.checkCancellation()
            guard let table = tables[name], table.location?.valid == true else { continue }
            var byClass = [String: [String]]()
            let inventory = MapTone.inventory(table)
            if includePatterns { patterns[name] = MapTonePattern(inventory) }
            for tone in inventory where !tone.name.isEmpty {
                if pitches[tone.name] == nil && byClass[tone.name] == nil { categories.append(tone.name) }
                byClass[tone.name, default: []].append(tone.pitch.isEmpty ? "—" : tone.pitch)
            }
            for (key, values) in byClass {
                pitches[key, default: [:]][name] = values.joined(separator: " / ")
            }
        }
    }

    func values(for category: String) -> [String: String] { pitches[category] ?? [:] }
}

struct MapToneSelection {
    let categories: [String]
    var current: String

    init(categories: [String], current: String) {
        self.categories = categories
        self.current = current
    }

    init(inventory: [MapTone], current: String) {
        var seen = Set<String>()
        categories = inventory.map(\.name).filter { !$0.isEmpty && seen.insert($0).inserted }
        self.current = current
    }
}

struct MapReadingContext: Identifiable {
    let id = UUID()
    let table: TablePackage
    let character: String
    let lines: [MapSearchResult.Line]
    let tones: [MapTone]
    let showNotes: Bool
    let comparing: String?

    init(table: TablePackage, character: String, lines: [MapSearchResult.Line],
         showNotes: Bool, comparing: String?) {
        self.table = table
        self.character = character
        self.tones = MapTone.inventory(table)
        self.showNotes = showNotes
        self.comparing = comparing
        var seen = Set<String>()
        self.lines = showNotes ? lines : lines.filter { seen.insert($0.pronunciation).inserted }
    }
}

struct MapReadingSheet: View {
    let context: MapReadingContext
    let compare: (MapToneSelection) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = 0
    @AppStorage("toneStyle") private var toneStyle = "baSheng"
    @AppStorage("pitchStyle") private var pitchStyle = "curve"

    private var highlighted: [MapTone] {
        if let comparing = context.comparing { return context.tones.filter { $0.name == comparing } }
        guard context.lines.indices.contains(selected) else { return [] }
        let keys = Set(MapTone.keys(in: context.lines[selected].pronunciation))
        return context.tones.filter { keys.contains($0.id) }
    }

    var body: some View {
        let active = highlighted
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(context.lines.indices, id: \.self) { i in
                        reading(context.lines[i], at: i)
                    }
                    if !context.lines.isEmpty { Divider().padding(.vertical, 5) }
                    HStack {
                        Text(ui("聲調")).font(.headline)
                        Spacer()
                        if let first = active.first, !first.name.isEmpty {
                            Button(ui("聲調對比")) { start(first) }
                                .accessibilityIdentifier("compareReadingTone")
                        }
                    }.padding(.bottom, 5)
                    if context.tones.isEmpty {
                        Text(ui("未標註")).foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 6)], spacing: 6) {
                            ForEach(context.tones) { tone in
                                tile(tone, active: active.contains(tone))
                            }
                        }
                    }
                }.padding()
            }
            .navigationTitle([context.table.name, context.character].filter { !$0.isEmpty }.joined(separator: " · "))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ui("完成")) { dismiss() }
                }
            }
            .appPageStyle()
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func reading(_ line: MapSearchResult.Line, at i: Int) -> some View {
        let parts = ToneDisplay.parts(line.pronunciation, table: context.table, style: toneStyle, pitchStyle: pitchStyle)
        let keys = MapTone.keys(in: line.pronunciation)
        let categories = keys.compactMap { key in context.tones.first { $0.id == key }?.name }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                SystemText(line.pronunciation, parts: parts)
                if !line.pronunciation.isEmpty {
                    IPAPlayButton(request: IPARequest(line.pronunciation, table: context.table))
                }
                Spacer(minLength: 6)
                Button {
                    selected = i
                } label: {
                    HStack(spacing: 6) {
                        Text(categories)
                        Image(systemName: selected == i ? "checkmark.circle.fill" : "circle")
                    }.frame(minHeight: 40).contentShape(Rectangle())
                }
                .accessibilityLabel(line.pronunciation + " " + categories)
                .accessibilityIdentifier("mapReadingRow-\(i)")
            }
            if context.showNotes && !line.note.isEmpty {
                SystemText(line.note, color: .secondaryLabel).font(.subheadline)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(selected == i ? AppAccent.color.opacity(0.13) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { selected = i }
    }

    private func start(_ tone: MapTone) {
        compare(MapToneSelection(inventory: context.tones, current: tone.name))
        dismiss()
    }

    private func tile(_ tone: MapTone, active: Bool) -> some View {
        let levels = MapTone.levels(tone.pitch)
        return Button { start(tone) } label: {
            VStack(spacing: 5) {
                Text(tone.name.isEmpty ? tone.id : tone.name).font(.subheadline)
                Canvas { canvas, size in
                    let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
                    for level in [1, 3, 5] {
                        canvas.stroke(Path(MapTone.path([level, level], in: rect)), with: .foreground, lineWidth: 0.3)
                    }
                    canvas.stroke(Path(MapTone.path(levels, in: rect)), with: .foreground,
                                  style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }.frame(width: 42, height: 25).opacity(levels.isEmpty ? 0 : 1)
                Text(tone.pitch.isEmpty ? "—" : tone.pitch).font(.callout.monospacedDigit())
            }
            .padding(.vertical, 8).frame(maxWidth: .infinity)
            .foregroundStyle(active ? AppAccent.color : Color.primary)
            .background(active ? AppAccent.color.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain).disabled(tone.name.isEmpty)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("mapTone-" + tone.id)
    }
}
