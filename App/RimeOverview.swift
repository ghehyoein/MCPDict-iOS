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
    var live = false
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
                TextField(ui("輸入漢字反查"), text: $input)
                    .textFieldStyle(.roundedBorder).focused($focused).autocorrectionDisabled()
                    .onSubmit { focused = false }
                    .onChange(of: Data(input.utf8)) {
                        query = RimeQuery(word: input, live: true)
                    }
                    .accessibilityIdentifier("rimeInput")
                Button(ui("查詢"), action: submit).accessibilityIdentifier("rimeLookup")
                if !input.isEmpty {
                    Button(ui("清除")) { input = ""; focused = false }
                }
            }.padding(.horizontal)
            RimeBrowser(book: book, query: query, focused: $focused).id(book)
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
    @FocusState.Binding var focused: Bool
    @State private var index: RimeIndex?
    @State private var failure: String?

    var body: some View {
        Group {
            if let index {
                RimeColumns(index: index, query: query, focused: $focused)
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
    @FocusState.Binding var focused: Bool
    @State private var heading = 0
    @State private var initial = ""
    @State private var tone = ""
    @State private var target: RimeLocation?
    @State private var comparison: RimeLocation?
    @State private var detail: RimeLocation?
    @State private var pushed: RimeLocation?
    @State private var jump: RimeLocation?

    @State private var options = RimeOptions()
    @State private var editingOptions = false
    @State private var showingMatches = false
    @State private var liveMatches = false
    @State private var results = [RimeLookup]()
    @State private var activeWord = ""
    @State private var completedQuery: UUID?

    private func locations(_ i: Int) -> [RimeLocation] {
        index.page(i, initial: initial, options: options, tone: tone).rows
    }

    var body: some View {
        Group {
            if liveMatches {
                VStack(spacing: 0) {
                    HStack {
                        Text(ui("反查結果")).font(.headline)
                        Spacer()
                        Button(ui("完成")) { finishLookup() }
                            .accessibilityIdentifier("finishLiveLookup")
                    }.padding(.horizontal).frame(minHeight: 40)
                    matchList.scrollDismissesKeyboard(.interactively)
                }
            } else {
                columns
            }
        }
        .toolbar {
            if !index.choices.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editingOptions = true } label: {
                        Image(systemName: options == RimeOptions() ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }.accessibilityLabel(ui("排序與篩選")).accessibilityIdentifier("rimeOptions")
                }
            }
        }
        .task(id: query.id) {
            // Returning from a detail view must not resubmit a batch or reopen its sheet.
            guard completedQuery != query.id else { return }
            if query.live && !query.word.isEmpty {
                do { try await Task.sleep(for: .milliseconds(180)) }
                catch { return }
            }
            let source = index
            let request = query
            let task = Task.detached(priority: .userInitiated) {
                // Leave phonetic composition in the editor. Only look up committed Han characters live.
                let input = request.live ? request.word.filter { character in
                    character.unicodeScalars.first?.properties.isIdeographic == true
                } : request.word
                return try source.lookup(input)
            }
            let found = await withTaskCancellationHandler {
                try? await task.value
            } onCancel: { task.cancel() }
            guard !Task.isCancelled, let found else { return }
            completedQuery = query.id
            results = found
            if found.isEmpty { jump = nil; detail = nil }
            selectFirstMatch()
            liveMatches = query.live && !found.isEmpty
            showingMatches = !query.live && found.count > 1
        }
        .navigationDestination(item: $pushed) { location in
            RimeDetail(index: index, locations: locations(location.heading),
                       start: location, highlight: activeWord, inline: false) { _ in }
        }
        .sheet(isPresented: $editingOptions) {
            RimeOptionsView(index: index, draft: options) { draft in
                guard draft != options else { return }
                if draft.filters != options.filters { tone = "" }
                options = draft
                let visible = index.visibleHeadings(draft)
                if !visible.contains(heading) { heading = visible.min() ?? heading }
                var rows = locations(heading)
                if rows.isEmpty && !initial.isEmpty {
                    initial = ""
                    rows = locations(heading)
                }
                if let detail, !rows.contains(detail) { self.detail = nil }
                if let target, !rows.contains(target) {
                    self.target = nil
                    // Prefer another reading of the chosen character before moving to another word.
                    if initial.isEmpty { selectFirstMatch(preferred: activeWord) }
                }
                jump = detail ?? target ?? rows.first
            }
        }
        .sheet(isPresented: $showingMatches) { lookupList }
        .sheet(item: $comparison) { location in
            if let gy = index[location].guangyun {
                RimeComparison(index: index, reading: gy, options: options) { match in
                    comparison = nil
                    locate(match)
                }
            }
        }
    }

    private var columns: some View {
        VStack(spacing: 4) {
            if !results.isEmpty { reverseBar }
            GeometryReader { geometry in
                let wide = geometry.size.width >= 850
                let page = index.page(heading, initial: initial, options: options, tone: tone)
                let rows = page.rows
                ScrollViewReader { sidebar in
                    HStack(spacing: 0) {
                        directory
                            .frame(width: min(155, max(76, geometry.size.width * 0.21)))
                            .onChange(of: heading) { sidebar.scrollTo(heading, anchor: .center) }
                            .onChange(of: jump, initial: true) {
                                if let target, jump == target { sidebar.scrollTo(target.heading, anchor: .center) }
                            }
                        Divider()
                        VStack(spacing: 0) {
                            if !page.tones.isEmpty { toneBar(page.tones) }
                            controls(sidebar, initials: page.initials)
                            if rows.isEmpty {
                                Text(ui("沒有符合篩選條件的結果")).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                RimeResults(index: index, heading: heading, locations: rows, axis: options.order.first,
                                            target: target, jump: $jump, selected: wide ? detail : nil) { location in
                                    if wide { detail = location } else { pushed = location }
                                }
                            }
                        }
                        if wide, let location = detail ?? rows.first {
                            Divider()
                            RimeDetail(index: index, locations: rows, start: location,
                                       highlight: activeWord, inline: true) { detail = $0 }
                                .id(location)
                                .frame(width: geometry.size.width * 0.41)
                        }
                    }
                }
            }
        }
    }

    private func selectFirstMatch(preferred: String = "") {
        target = nil
        activeWord = ""
        if !preferred.isEmpty,
           let selected = results.first(where: { $0.id == Data(preferred.utf8) }),
           let match = index.arranged(selected.matches, options: options).first {
            activeWord = preferred
            locate(match)
            return
        }
        for result in results {
            if let first = index.arranged(result.matches, options: options).first {
                activeWord = result.word
                locate(first)
                break
            }
        }
    }

    private func locate(_ location: RimeLocation) {
        heading = location.heading
        tone = ""
        initial = ""
        target = location
        jump = location
        detail = location
    }

    private func emptyMessage(_ result: RimeLookup) -> String {
        if !result.matches.isEmpty { return ui("沒有符合篩選條件的結果") }
        return ui(index.book == "廣韻" ? "廣韻未收此字" : "未收此字")
    }

    private func finishLookup() {
        focused = false
        liveMatches = false
        showingMatches = false
    }

    private var lookupList: some View {
        NavigationStack {
            matchList
                .navigationTitle(ui("反查結果")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(ui("完成")) { finishLookup() }.accessibilityIdentifier("closeRimeMatches")
                    }
                }
        }
    }

    private var matchList: some View {
        List {
            ForEach(results) { result in
                let matches = index.arranged(result.matches, options: options)
                Section {
                    if matches.isEmpty { Text(emptyMessage(result)).foregroundStyle(.secondary) }
                    ForEach(matches) { location in
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                activeWord = result.word
                                locate(location)
                                finishLookup()
                            } label: {
                                HStack {
                                    RimeText(readingTitle(location)).multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right").font(.caption)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.borderless)
                            RimeMatchDetails(index: index, location: location, result: result)
                        }
                    }
                } header: {
                    RimeText(result.word + " · " + String(matches.count)).font(.headline)
                        .foregroundStyle(.primary).textCase(nil)
                }
            }
        }
        .appPageStyle()
    }

    private var reverseBar: some View {
        HStack {
            if results.count > 1 {
                Button { showingMatches = true } label: {
                    Label(ui("反查結果"), systemImage: "list.bullet")
                }.accessibilityIdentifier("rimeMatches")
                if !activeWord.isEmpty { RimeText(activeWord).font(.headline) }
            } else if let result = results.first {
                let matches = index.arranged(result.matches, options: options)
                if matches.isEmpty {
                    Text(emptyMessage(result)).foregroundStyle(.secondary)
                } else {
                    Menu {
                        ForEach(matches) { location in
                            Button { locate(location) } label: { RimeText(readingTitle(location)) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            RimeText(target.map(readingTitle) ?? ui("音韻地位")).lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").font(.caption)
                        }
                    }.accessibilityIdentifier("rimeReadings")
                }
            }
            Spacer()
            if let target, index[target].guangyun != nil {
                Button(ui("比對條件")) { comparison = target }
                    .accessibilityIdentifier("rimeCompare")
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
        let visible = index.visibleHeadings(options)
        return List {
            ForEach(index.directory) { part in
                let indices = part.indices.filter(visible.contains)
                if !indices.isEmpty {
                    Section {
                        ForEach(indices, id: \.self) { i in
                            Button {
                                heading = i
                                tone = ""
                                initial = ""
                                target = nil
                                activeWord = ""
                                detail = nil
                                jump = locations(i).first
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
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func toneBar(_ labels: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(labels.count > 1 ? [""] + labels : labels, id: \.self) { label in
                    let selected = label == tone || labels.count == 1
                    Button {
                        guard !selected else { return }
                        tone = label
                        var rows = locations(heading)
                        if rows.isEmpty && !initial.isEmpty {
                            initial = ""
                            rows = locations(heading)
                        }
                        if let target, !rows.contains(target) {
                            self.target = nil
                            activeWord = ""
                        }
                        detail = nil
                        jump = rows.first
                    } label: {
                        RimeText(label.isEmpty ? ui("全部") : label, size: 15)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .padding(.horizontal, 9).frame(minHeight: 32)
                            .background(AppAccent.color.opacity(selected ? 0.16 : 0),
                                        in: RoundedRectangle(cornerRadius: 9))
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(selected ? AppAccent.color : Color.primary)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("rimeTone-" + label)
                }
            }.padding(.horizontal, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
        .id(heading)
    }

    private func controls(_ sidebar: ScrollViewProxy, initials: [String]) -> some View {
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
                    jump = locations(heading).first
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
    let axis: RimeAxis?
    let target: RimeLocation?
    @Binding var jump: RimeLocation?
    let selected: RimeLocation?
    let open: (RimeLocation) -> Void

    var body: some View {
        let groups = resultGroups
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if groups.count > 1 && showSectionLinks {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(groups) { group in
                                Button(shortTitle(group.title)) {
                                    if let first = group.rows.first { proxy.scrollTo(first, anchor: .top) }
                                }
                                .font(.subheadline).buttonStyle(.bordered)
                                .accessibilityIdentifier("rimeSection-\(group.id)")
                            }
                        }.padding(.horizontal, 8)
                    }.frame(minHeight: 43)
                }
                List {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.rows) { location in
                                Button { open(location) } label: {
                                    RimeSummary(group: index[location], context: axis == nil ? "" :
                                        index.headings[heading].sections[location.section].label)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("rimeEntry-\(heading)-\(location.section)-\(location.row)")
                                .listRowInsets(EdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 10))
                                .listRowBackground(location == target || location == selected
                                    ? AppAccent.color.opacity(0.13) : Color(uiColor: AppTheme.surface))
                            }
                        } header: {
                            if !group.title.isEmpty {
                                Text(group.title).textCase(nil)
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

    private var showSectionLinks: Bool {
        if index.headings[heading].sections.first?.toneLabel == nil { return true }
        return axis != nil && axis != .tone
    }

    private struct ResultGroup: Identifiable {
        let id: Int
        let title: String
        let rows: [RimeLocation]
    }

    private var resultGroups: [ResultGroup] {
        if let axis {
            let buckets = Dictionary(grouping: locations) { index[$0].features[axis] }
            let values = index.choices[axis] ?? []
            return values.enumerated().compactMap { offset, value in
                guard let rows = buckets[value] else { return nil }
                let title = value.isEmpty ? ui("未標註") : value
                return ResultGroup(id: offset, title: title, rows: rows)
            }
        }
        let sections = index.headings[heading].sections
        let buckets = Dictionary(grouping: locations, by: \.section)
        return sections.indices.compactMap { j in
            guard let rows = buckets[j] else { return nil }
            return ResultGroup(id: j, title: sections[j].label, rows: rows)
        }
    }

    private func shortTitle(_ name: String) -> String {
        guard index.book == "廣韻", let tone = name.firstIndex(of: "聲") else { return name }
        return String(name[..<tone].suffix(1)) + " " + String(name[name.index(after: tone)...].drop(while: { $0.isNumber }))
    }
}

private struct RimeSummary: View {
    let group: RimeIndex.Group
    let context: String

    var body: some View {
        HStack(spacing: 8) {
            RimeText(group.head, size: 22).font(.title2.weight(.medium))
                .frame(minWidth: 30, maxWidth: 52)
            VStack(alignment: .leading, spacing: 3) {
                if !context.isEmpty { Text(context).font(.caption).foregroundStyle(.secondary) }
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
