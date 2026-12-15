import SwiftUI

enum RimeCategory: String, CaseIterable {
    case historical = "歷史音"
    case regional = "地方韻書"
    case ancient = "上古韻部"

    func displayTitle(for book: String) -> String {
        guard self == .regional else { return book }
        switch book {
        case "分韻撮要": return book + "（" + ui("廣州") + "）"
        case "荆音韻彙": return book + "（" + ui("宜興") + "）"
        default: return book
        }
    }

    var books: [String] {
        switch self {
        case .historical: return ["廣韻", "集韻", "平水韻", "蒙古字韻", "中原音韻", "西儒耳目資"]
        case .regional: return ["分韻撮要", "荆音韻彙", "蘇州評彈音韻"]
        case .ancient: return ["王力", "李方桂", "鄭張尚芳", "古音匯纂"]
        }
    }
}

// A second submit of the same text must recenter both lists after manual browsing.
private struct RimeQuery {
    let id = UUID()
    let word: String
}

struct RimeOverview: View {
    @State private var book = "廣韻"
    @State private var input = ""
    @State private var query = RimeQuery(word: "")
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(ui(RimeCategory.allCases.first { $0.books.contains(book) }?.rawValue ?? "韻書"))
                Spacer()
                Picker(ui("韻書"), selection: $book) {
                    ForEach(RimeCategory.allCases, id: \.self) { category in
                        Section(ui(category.rawValue)) {
                            ForEach(category.books, id: \.self) { title in
                                Text(category.displayTitle(for: title)).tag(title)
                            }
                        }
                    }
                }.labelsHidden().pickerStyle(.menu).accessibilityIdentifier("rimeBook")
            }.padding(.horizontal)
            HStack {
                TextField(ui("輸入單字反查"), text: $input)
                    .textFieldStyle(.roundedBorder).focused($focused).autocorrectionDisabled()
                    .onSubmit(submit).accessibilityIdentifier("rimeInput")
                Button(ui("查詢"), action: submit).accessibilityIdentifier("rimeLookup")
                if !query.word.isEmpty {
                    Button(ui("清除")) { input = ""; submit() }
                }
            }.padding(.horizontal)
            RimeBrowser(book: book, query: query).id(book)
        }.appPageStyle().navigationTitle(ui("韻書總覽")).navigationBarTitleDisplayMode(.inline)
    }

    private func submit() {
        focused = false
        query = RimeQuery(word: input.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

private struct RimeBrowser: View {
    let book: String
    let query: RimeQuery
    @State private var index: RimeIndex?
    @State private var failure: String?

    var body: some View {
        Group {
            if let index {
                RimeColumns(index: index, query: query)
            } else if let failure {
                Text(failure)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard index == nil else { return }
            let name = book
            let loading = Task.detached(priority: .userInitiated) { try RimeIndex(book: name) }
            do {
                let loaded = try await withTaskCancellationHandler {
                    try await loading.value
                } onCancel: { loading.cancel() }
                guard !Task.isCancelled else { return }
                index = loaded
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

private struct RimeColumns: View {
    let index: RimeIndex
    let query: RimeQuery
    @State private var heading = 0
    @State private var initial = ""
    @State private var readings = [RimeLocation]()
    @State private var target: RimeLocation?
    @State private var comparison: RimeLocation?
    @State private var detail: RimeLocation?
    @State private var pushed: RimeLocation?
    @State private var jump: RimeLocation?

    var body: some View {
        VStack(spacing: 4) {
            if !query.word.isEmpty { reverseBar }
            GeometryReader { geometry in
                let wide = geometry.size.width >= 850
                let locations = index.locations(heading, initial: initial)
                ScrollViewReader { sidebar in
                    HStack(spacing: 0) {
                        directory
                            .frame(width: min(155, max(76, geometry.size.width * 0.21)))
                            .onChange(of: jump, initial: true) {
                                if let target, jump == target { sidebar.scrollTo(target.heading, anchor: .center) }
                            }
                        Divider()
                        VStack(spacing: 0) {
                            controls(sidebar)
                            RimeResults(index: index, heading: heading, locations: locations,
                                        target: target, jump: $jump, selected: wide ? detail : nil) { location in
                                if wide { detail = location } else { pushed = location }
                            }
                        }
                        if wide {
                            Divider()
                            if let location = detail ?? locations.first {
                                RimeDetail(index: index, locations: locations, start: location,
                                           highlight: query.word, inline: true) { detail = $0 }
                                    .id(location)
                                    .frame(width: geometry.size.width * 0.41)
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: query.id, initial: true) {
            readings = query.word.isEmpty ? [] : index.readings(query.word)
            if let first = readings.first { locate(first) }
            else { target = nil }
        }
        .navigationDestination(item: $pushed) { location in
            RimeDetail(index: index, locations: index.locations(location.heading, initial: initial),
                       start: location, highlight: query.word, inline: false) { _ in }
        }
        .sheet(item: $comparison) { location in
            if let gy = index[location].guangyun {
                RimeComparison(index: index, reading: gy) { match in
                    comparison = nil
                    locate(match)
                }
            }
        }
    }

    private func locate(_ location: RimeLocation) {
        heading = location.heading
        initial = ""
        target = location
        jump = location
        detail = location
    }

    private var reverseBar: some View {
        HStack {
            if readings.isEmpty {
                Text(ui(index.book == "廣韻" ? "廣韻未收此字" : "未收此字")).foregroundStyle(.secondary)
            } else {
                Menu {
                    ForEach(readings) { location in
                        Button { locate(location) } label: { RimeText(readingTitle(location)) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        RimeText(target.map(readingTitle) ?? ui("音韻地位")).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                }.accessibilityIdentifier("rimeReadings")
                Spacer()
                if let target, index[target].guangyun != nil {
                    Button(ui("比對條件")) { comparison = target }
                        .accessibilityIdentifier("rimeCompare")
                }
            }
        }.font(.subheadline).padding(.horizontal)
    }

    private func readingTitle(_ location: RimeLocation) -> String {
        let entry = index[location]
        if let gy = entry.guangyun { return gy.label }
        let name = index.headings[location.heading].sections[location.section].label
        return [index.path(location.heading), name, entry.head, entry.initial, entry.caption]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var directory: some View {
        List {
            ForEach(index.directory) { part in
                Section {
                    ForEach(part.indices, id: \.self) { i in
                        Button {
                            heading = i
                            initial = ""
                            target = nil
                            detail = nil
                            jump = RimeLocation(heading: i, section: 0, row: 0)
                        } label: {
                            RimeText(index.headings[i].name)
                                .font(index.headings[i].name.count > 3 ? .subheadline : .title3)
                                .fontWeight(heading == i ? .semibold : .regular)
                                .foregroundStyle(heading == i ? AppAccent.color : Color.primary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 3)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(heading == i ? AppAccent.color.opacity(0.14) : .clear,
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("rimeSidebar-\(i)")
                        .accessibilityAddTraits(heading == i ? .isSelected : [])
                        .listRowInsets(EdgeInsets(top: 1, leading: 5, bottom: 1, trailing: 5))
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    }
                } header: {
                    if !part.title.isEmpty {
                        Text(part.title).font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .listRowInsets(EdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 2))
                    }
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func controls(_ sidebar: ScrollViewProxy) -> some View {
        let initials = index.headings[heading].initials
        return HStack(spacing: 4) {
            Button(index.path(heading)) { sidebar.scrollTo(heading, anchor: .center) }
                .accessibilityIdentifier("rimeHeading")
                .accessibilityValue(index.headings[heading].name)
            Spacer(minLength: 0)
            if !initials.isEmpty {
                Picker(ui("聲母"), selection: Binding(get: { initial }, set: { value in
                    initial = value
                    if let target, !value.isEmpty, index[target].initial != value { self.target = nil }
                    detail = nil
                    jump = index.locations(heading, initial: value).first
                })) {
                    Text(ui("全部聲母")).tag("")
                    ForEach(initials, id: \.self) { text in
                        Text(text).tag(text)
                    }
                }.pickerStyle(.menu).labelsHidden().accessibilityIdentifier("rimeInitial")
            }
        }
        .font(.subheadline).frame(minHeight: 40).padding(.horizontal, 10)
    }
}

private struct RimeResults: View {
    let index: RimeIndex
    let heading: Int
    let locations: [RimeLocation]
    let target: RimeLocation?
    @Binding var jump: RimeLocation?
    let selected: RimeLocation?
    let open: (RimeLocation) -> Void

    var body: some View {
        let sections = index.headings[heading].sections
        let buckets = Dictionary(grouping: locations, by: \.section)
        let visible = sections.indices.filter { buckets[$0] != nil }
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if visible.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(visible, id: \.self) { j in
                                Button(shortTitle(sections[j].label)) {
                                    if let first = buckets[j]?.first { proxy.scrollTo(first, anchor: .top) }
                                }
                                .font(.subheadline).buttonStyle(.bordered)
                                .accessibilityIdentifier("rimeSection-\(j)")
                            }
                        }.padding(.horizontal, 8)
                    }.frame(minHeight: 43)
                }
                List {
                    ForEach(visible, id: \.self) { j in
                        Section {
                            ForEach(buckets[j] ?? []) { location in
                                Button { open(location) } label: {
                                    RimeSummary(group: index[location])
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("rimeEntry-\(heading)-\(j)-\(location.row)")
                                .listRowInsets(EdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 10))
                                .listRowBackground(location == target || location == selected
                                    ? AppAccent.color.opacity(0.13) : Color(uiColor: AppTheme.surface))
                            }
                        } header: {
                            if !sections[j].label.isEmpty {
                                Text(sections[j].label).textCase(nil)
                            }
                        }
                    }
                }
                .listStyle(.plain).appPageStyle()
                .task(id: jump) {
                    guard let destination = jump, locations.contains(destination) else { return }
                    await Task.yield()
                    guard !Task.isCancelled, jump == destination else { return }
                    proxy.scrollTo(destination, anchor: target == destination ? .center : .top)
                    jump = nil
                }
            }
        }
    }

    private func shortTitle(_ name: String) -> String {
        guard index.book == "廣韻", let tone = name.firstIndex(of: "聲") else { return name }
        return String(name[..<tone].suffix(1)) + " " + String(name[name.index(after: tone)...].drop(while: { $0.isNumber }))
    }
}

private struct RimeSummary: View {
    let group: RimeIndex.Group

    var body: some View {
        HStack(spacing: 8) {
            RimeText(group.head, size: 22).font(.title2.weight(.medium))
                .frame(minWidth: 30, maxWidth: 52)
            VStack(alignment: .leading, spacing: 3) {
                if !group.caption.isEmpty { RimeText(group.caption, size: 15).font(.subheadline.weight(.medium)) }
                if let gy = group.guangyun {
                    Text(gy.position).font(.subheadline).foregroundStyle(AppAccent.color)
                } else {
                    if !group.initial.isEmpty {
                        Text(ui("聲母") + " " + group.initial).font(.caption).foregroundStyle(AppAccent.color)
                    }
                    if !group.preview.isEmpty {
                        RimeText(group.preview, size: 15).font(.subheadline).lineLimit(2)
                    } else if group.caption.isEmpty, let note = group.notes.first, !note.isEmpty {
                        RimeText(note, size: 15).font(.subheadline).lineLimit(2)
                    }
                }
                Text(ui("字數") + " " + String(group.characters.count)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Keep native Text sizing and button hit testing. SwiftUI does not always
/// inherit UIKit's font cascade for extension-plane headwords (e.g. 𥎰).
struct RimeText: View {
    let value: String
    @ScaledMetric private var size: CGFloat
    @AppStorage("glyphStandard") private var standard = ""

    init(_ value: String, size: CGFloat = 17) {
        self.value = value
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    var body: some View {
        if value.unicodeScalars.contains(where: {
            (0x3400...0x4DBF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) || $0.value >= 0x20000
        }) {
            Text(attributed)
        } else {
            Text(value)
        }
    }

    private var attributed: AttributedString {
        let styled = GlyphStandard.attributed(value, font: .systemFont(ofSize: size),
                                              standard: GlyphStandard(rawValue: standard) ?? .system)
        var result = AttributedString()
        styled.enumerateAttribute(.font, in: NSRange(location: 0, length: styled.length)) { attribute, range, _ in
            var part = AttributedString((value as NSString).substring(with: range))
            if let font = attribute as? UIFont, font.fontName.hasPrefix("Plangothic") {
                part.font = Font.custom(font.fontName, fixedSize: size)
            }
            result.append(part)
        }
        return result
    }
}
