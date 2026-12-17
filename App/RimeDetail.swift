import SwiftUI

struct RimeDetail: View {
    let index: RimeIndex
    let locations: [RimeLocation]
    let highlight: String
    let inline: Bool
    let changed: (RimeLocation) -> Void
    @State private var offset: Int
    @State private var citations = ""

    init(index: RimeIndex, locations: [RimeLocation], start: RimeLocation,
         highlight: String, inline: Bool, changed: @escaping (RimeLocation) -> Void) {
        self.index = index
        self.locations = locations
        self.highlight = highlight
        self.inline = inline
        self.changed = changed
        _offset = State(initialValue: locations.firstIndex(of: start) ?? 0)
    }

    var body: some View {
        if locations.indices.contains(offset) {
            let location = locations[offset]
            let group = index[location]
            let title = ui(group.guangyun == nil ? "韻部詳情" : "小韻詳情")
            if inline {
                VStack(spacing: 0) {
                    HStack {
                        Text(title).font(.headline)
                        Spacer()
                        arrows
                    }.padding(.horizontal, 10)
                    content(location, group)
                }
            } else {
                content(location, group)
                    .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItemGroup(placement: .topBarTrailing) { arrows } }
            }
        }
    }

    private var arrows: some View {
        HStack(spacing: 0) {
            Button { move(-1) } label: {
                Image(systemName: "chevron.left").frame(width: 40, height: 44)
            }.disabled(offset == 0).accessibilityLabel(ui("上一條")).accessibilityIdentifier("rimePrev")
            Button { move(1) } label: {
                Image(systemName: "chevron.right").frame(width: 40, height: 44)
            }.disabled(offset + 1 >= locations.count).accessibilityLabel(ui("下一條")).accessibilityIdentifier("rimeNext")
        }
    }

    private func move(_ step: Int) {
        let next = offset + step
        guard locations.indices.contains(next) else { return }
        citations = ""
        offset = next
        changed(locations[next])
    }

    private func content(_ location: RimeLocation, _ group: RimeIndex.Group) -> some View {
        let section = index.headings[location.heading].sections[location.section]
        let path = [index.book, index.path(location.heading), section.label].filter { !$0.isEmpty }
        return List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(path.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        RimeText(group.head, size: 34).font(.largeTitle.weight(.semibold)).foregroundStyle(AppAccent.color)
                            .accessibilityIdentifier("rimeHead")
                        if !group.caption.isEmpty { RimeText(group.caption).font(.headline) }
                    }
                    if let gy = group.guangyun {
                        Text(gy.position).font(.headline)
                        Text(ui("小韻號") + " " + gy.number).font(.subheadline).foregroundStyle(.secondary)
                    } else if !group.initial.isEmpty {
                        Text(ui("聲母") + " " + group.initial)
                    }
                }.textSelection(.enabled)
            } footer: {
                if index.book == "王力" || index.book == "李方桂" {
                    Text("中央研究院 · 小學堂 · 先秦_" + index.book + "系統")
                } else if index.book == "平水韻" {
                    Text(ui("反切及釋義引自《廣韻》"))
                }
            }
            Section(ui("字數") + " " + String(group.characters.count)) {
                ForEach(group.characters.indices, id: \.self) { i in
                    let char = group.characters[i]
                    let matched = !highlight.isEmpty && RimeIndex.keys(char).contains(Data(highlight.utf8))
                    HStack(alignment: .top, spacing: 12) {
                        SystemText(char, color: matched ? AppAccent.uiColor : AppTheme.text, pointSize: 23, weight: .medium)
                            .frame(width: char.count > 1 ? 84 : 36)
                        if group.notes.indices.contains(i), !group.notes[i].isEmpty {
                            SystemText(group.notes[i])
                        }
                    }
                }
            }
            if !citations.isEmpty {
                Section(ui("古音匯纂")) { SystemText(citations) }
            }
        }
        .id(location).appPageStyle()
        .task(id: location) {
            guard index.book == "古音匯纂", let word = group.characters.first else { return }
            let reference = try? await CharacterReferenceIndex.shared.lookup(word)
            if !Task.isCancelled { citations = reference?.values["匯纂"] ?? "" }
        }
    }
}

struct RimeComparison: View {
    let index: RimeIndex
    let reading: GyGroup
    let options: RimeOptions
    let select: (RimeLocation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var fields = Set(GyField.allCases)

    var body: some View {
        let matches = index.arranged(index.matching(reading, fields: fields), options: options)
        NavigationStack {
            List {
                Section {
                    ForEach(GyField.allCases, id: \.self) { field in
                        Toggle(isOn: Binding(get: { fields.contains(field) }, set: { enabled in
                            if enabled { fields.insert(field) } else { fields.remove(field) }
                        })) {
                            HStack {
                                Text(ui(field.rawValue))
                                Spacer()
                                Text(reading.value(field).isEmpty ? "—" : reading.value(field))
                            }
                        }
                    }
                } header: { RimeText(reading.label, size: 13) }
                Section(ui("結果") + " · " + String(matches.count)) {
                    ForEach(matches) { match in
                        let group = index[match]
                        Button { select(match) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                RimeText(group.guangyun?.label ?? group.head).font(.headline)
                                RimeText(group.characters.joined(separator: " ")).foregroundStyle(.primary)
                            }
                        }
                    }
                }
            }
            .appPageStyle().navigationTitle(ui("比對條件"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(ui("完成")) { dismiss() } } }
        }
    }
}
