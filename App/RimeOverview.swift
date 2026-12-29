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

// Keep quick filters for this visit without retaining any book's reverse index.
private final class RimeBookmarks {
    struct Position {
        let heading: Int
        let tone, initial: String
    }
    var positions = [String: Position]()
}

struct RimeOverview: View {
    @State private var bookmarks = RimeBookmarks()
    @State private var book = "廣韻"
    @State private var input = ""
    @State private var browsing = false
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
                        browsing = false
                    }
                    .accessibilityIdentifier("rimeInput")
                if !input.isEmpty {
                    Button(ui("清除")) { input = ""; focused = false }
                }
            }.padding(.horizontal)
            RimeBrowser(book: book, input: input, browsing: $browsing, bookmarks: bookmarks, focused: $focused).id(book)
        }.appPageStyle().navigationTitle(ui("韻書總覽")).navigationBarTitleDisplayMode(.inline)
    }
}

private struct RimeBrowser: View {
    let book: String
    let input: String
    @Binding var browsing: Bool
    let bookmarks: RimeBookmarks
    @FocusState.Binding var focused: Bool
    @State private var index: RimeIndex?
    @State private var failure: String?

    var body: some View {
        Group {
            if let index {
                RimeColumns(index: index, input: input, browsing: $browsing, bookmarks: bookmarks, focused: $focused)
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
    let input: String
    @Binding var browsing: Bool
    let bookmarks: RimeBookmarks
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
    @State private var editingOptions: RimePanel?
    @State private var results = [RimeLookup]()
    @State private var activeWord = ""
    @State private var completedInput: Data?
    @State private var prepared = false

    private var liveMatches: Bool { !browsing && !results.isEmpty }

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
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if index.sortableAxes.count > 1 {
                        Button {
                            focused = false
                            editingOptions = .sort
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                                .foregroundStyle(options.order.isEmpty ? Color.primary : AppAccent.color)
                        }
                        .accessibilityLabel(ui("排序")).accessibilityIdentifier("rimeSortMenu")
                    }
                    Button {
                        focused = false
                        editingOptions = .filter
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .foregroundStyle(options.filters.isEmpty ? Color.primary : AppAccent.color)
                            .overlay(alignment: .topTrailing) {
                                if !options.filters.isEmpty {
                                    Text(String(options.filters.count)).font(.caption2.bold())
                                        .foregroundStyle(Color(uiColor: .systemBackground))
                                        .frame(width: 16, height: 16)
                                        .background(AppAccent.color, in: Circle())
                                        .offset(x: 10, y: -8)
                                }
                            }
                    }.accessibilityLabel(ui(index.sortableAxes.count > 1 ? "篩選" : "篩選與分組"))
                        .accessibilityValue(String(options.filters.count)).accessibilityIdentifier("rimeOptions")
                }
            }
        }
        .onDisappear {
            if prepared {
                bookmarks.positions[index.book] = .init(heading: heading, tone: tone, initial: initial)
            }
        }
        .task(id: Data(input.utf8)) {
            if !prepared {
                options = index.restoredOptions()
                let visible = index.visibleHeadings(options)
                if let saved = bookmarks.positions[index.book], visible.contains(saved.heading) {
                    heading = saved.heading
                    let page = index.page(heading, initial: saved.initial, options: options, tone: saved.tone)
                    if !page.rows.isEmpty { tone = saved.tone; initial = saved.initial }
                } else { heading = visible.min() ?? 0 }
                prepared = true
            }
            // Retain a chosen reading after navigating back. Data keeps compatibility
            // ideographs distinct even when Swift considers the strings equivalent.
            let key = Data(input.utf8)
            guard completedInput != key else { return }
            if !input.isEmpty {
                do { try await Task.sleep(for: .milliseconds(180)) }
                catch { return }
            }
            let source = index
            let word = input
            let task = Task.detached(priority: .userInitiated) {
                try source.lookup(word.filter { $0.unicodeScalars.first?.properties.isIdeographic == true })
            }
            let found = await withTaskCancellationHandler {
                try? await task.value
            } onCancel: { task.cancel() }
            guard !Task.isCancelled, let found else { return }
            completedInput = key
            results = found
            jump = nil
            detail = nil
            selectFirstMatch()
        }
        .navigationDestination(item: $pushed) { location in
            RimeDetail(index: index, locations: locations(location.heading),
                       start: location, highlight: activeWord, inline: false) { _ in }
        }
        .sheet(item: $editingOptions) { panel in
            RimeOptionsView(index: index, draft: options, panel: panel) { draft in
                applyOptions(draft)
            }
        }
        .sheet(item: $comparison) { location in
            if let gy = index[location].guangyun {
                RimeComparison(index: index, reading: gy, options: options) { match in
                    comparison = nil
                    locate(match)
                }
            }
        }
    }

    private func applyOptions(_ draft: RimeOptions) {
        guard draft != options else { return }
        if let data = try? JSONEncoder().encode(draft) {
            UserDefaults.standard.set(data, forKey: RimeOptions.key(index.book))
        }
        if draft.filters != options.filters { tone = ""; initial = "" }
        options = draft
        let visible = index.visibleHeadings(draft)
        if !visible.contains(heading) { heading = visible.min() ?? heading }
        var rows = locations(heading)
        if rows.isEmpty && !initial.isEmpty {
            initial = ""
            rows = locations(heading)
        }
        if let detail, !rows.contains(detail) { self.detail = nil }
        if !results.isEmpty, target.map({ !draft.accepts(index[$0].features) }) ?? true {
            // Prefer another reading of the chosen character before moving to another word.
            selectFirstMatch(preferred: activeWord)
            if target != nil { return }
        }
        // A saved reverse lookup can refer to a different heading while browsing.
        jump = detail ?? target.flatMap { rows.contains($0) ? $0 : nil } ?? rows.first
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
                            .onChange(of: heading, initial: true) { sidebar.scrollTo(heading, anchor: .center) }
                            .onChange(of: jump, initial: true) {
                                if let target, jump == target { sidebar.scrollTo(target.heading, anchor: .center) }
                            }
                        Divider()
                        VStack(spacing: 0) {
                            if !page.tones.isEmpty { toneBar(page.tones) }
                            controls(sidebar, initials: page.initials)
                            if !options.filters.isEmpty { activeFilters }
                            if rows.isEmpty {
                                Text(ui("沒有符合篩選條件的結果")).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                RimeResults(index: index, heading: heading, locations: rows, order: options.order,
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
        browsing = true
        if let target { locate(target) }
    }

    private var matchList: some View {
        List {
            ForEach(results) { result in
                let matches = index.arranged(result.matches, options: options)
                Section {
                    if matches.isEmpty { Text(emptyMessage(result)).foregroundStyle(.secondary) }
                    ForEach(matches) { location in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 3) {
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
                                if let request = RimeReadings.captionRequest(index[location].caption, book: index.book) {
                                    IPAPlayButton(request: request)
                                }
                            }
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
            Button { browsing = false } label: {
                Label(ui("反查結果"), systemImage: "list.bullet").labelStyle(.titleAndIcon)
            }.accessibilityIdentifier("rimeMatches")
            if !activeWord.isEmpty { RimeText(activeWord).font(.headline) }
            Spacer(minLength: 0)
            if let target {
                Button { locate(target) } label: {
                    Label(ui("重新定位"), systemImage: "scope")
                }.accessibilityIdentifier("rimeRecenter")
            }
            if let target, index[target].guangyun != nil {
                Button(ui("比對條件")) { comparison = target }
                    .accessibilityIdentifier("rimeCompare")
            }
        }.font(.subheadline).lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal)
    }

    private var activeFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(RimeAxis.allCases, id: \.self) { axis in
                    if let filter = options.filters[axis] {
                        let values = (index.choices[axis] ?? []).filter(filter.contains)
                        Button {
                            var updated = options
                            updated.filters[axis] = nil
                            applyOptions(updated)
                        } label: {
                            HStack(spacing: 5) {
                                Text(axis.title(for: index.book))
                                Text(values.map { $0.isEmpty ? ui("未標註") : $0 }.joined(separator: "、"))
                                Image(systemName: "xmark").font(.caption2)
                            }.font(.footnote).padding(.horizontal, 9).padding(.vertical, 5)
                                .background(AppAccent.color.opacity(0.12), in: Capsule())
                        }.accessibilityIdentifier("rimeDrop-" + axis.rawValue)
                    }
                }
            }.padding(.horizontal, 10).padding(.bottom, 6)
        }.fixedSize(horizontal: false, vertical: true)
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
        ScrollViewReader { proxy in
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
                        .accessibilityIdentifier("rimeTone-" + label).id(label)
                    }
                }.padding(.horizontal, 6)
            }
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: tone, initial: true) {
                if labels.count > 1 { proxy.scrollTo(tone, anchor: .center) }
            }
        }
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
    let order: [RimeAxis]
    private var axis: RimeAxis? { order.first }
    let target: RimeLocation?
    @Binding var jump: RimeLocation?
    let selected: RimeLocation?
    let open: (RimeLocation) -> Void

    var body: some View {
        let groups = resultGroups
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                List {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.rows) { location in
                                let entry = index[location]
                                RimeSummary(book: index.book, group: entry, axis: axis,
                                            context: index.headings[heading].sections[location.section].label)
                                .rimeEntry(label: entry.guangyun?.label ?? entry.head + " " + entry.caption,
                                           identifier: "rimeEntry-\(heading)-\(location.section)-\(location.row)") {
                                    open(location)
                                }
                                .listRowInsets(EdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 10))
                                .listRowBackground(location == target || location == selected
                                    ? AppAccent.color.opacity(0.13) : Color(uiColor: AppTheme.surface))
                            }
                        } header: {
                            if !group.title.isEmpty {
                                HStack {
                                    RimeText(group.title, size: 14)
                                        .foregroundStyle(axis == nil ? Color.secondary : AppAccent.color)
                                    if order.count > 1 {
                                        Spacer()
                                        Text(order.dropFirst().map { $0.title(for: index.book) }.joined(separator: " › "))
                                            .font(.caption).multilineTextAlignment(.trailing)
                                    }
                                }.textCase(nil)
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
                let name = value.isEmpty ? ui("未標註") : value
                let title = axis.title(for: index.book) + "  " + name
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
}

private struct RimeSummary: View {
    let book: String
    let group: RimeIndex.Group
    let axis: RimeAxis?
    let context: String

    private var ancient: Bool { book == "王力" || book == "李方桂" }

    private var description: String {
        var fields = [String]()
        if !group.caption.isEmpty && axis != .final {
            fields.append(ancient ? ui("韻母") + " " + group.caption : group.caption)
        }
        if !group.initial.isEmpty && axis != .initial { fields.append(ui("聲母") + " " + group.initial) }
        if book == "平水韻" {
            fields.append(group.features.openness + group.features.division)
        }
        if let axis, book == "中原音韻" || book == "荆音韻彙" {
            if axis != .openness { fields.append(ui("呼") + " " + group.features.openness) }
            if axis != .tone { fields.append(group.features.tone) }
        } else if let axis, !context.isEmpty, context != group.features[axis] {
            fields.append(context)
        }
        return fields.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 8) {
            if !ancient {
                RimeText(group.head, size: 22).font(.title2.weight(.medium))
                    .frame(minWidth: 30, maxWidth: 52).allowsHitTesting(false)
            }
            VStack(alignment: .leading, spacing: 3) {
                if let gy = group.guangyun {
                    if axis != nil { Text(context).font(.caption).foregroundStyle(.secondary).allowsHitTesting(false) }
                    RimeText(group.caption, size: 15).font(.subheadline.weight(.medium)).allowsHitTesting(false)
                    Text(gy.position).font(.subheadline).foregroundStyle(AppAccent.color).allowsHitTesting(false)
                    if let raw = group.commonReading {
                        RimeReading(raw: raw, book: book, inButton: true)
                    }
                    Text(ui("字數") + " " + String(group.characters.count)).font(.caption).foregroundStyle(.secondary).allowsHitTesting(false)
                } else {
                    let title = description
                    if !title.isEmpty {
                        HStack(spacing: 3) {
                            RimeText(title, size: 16).font(.callout.weight(.medium))
                                .foregroundStyle(ancient ? AppAccent.color : Color.primary).allowsHitTesting(false)
                            if let request = RimeReadings.captionRequest(group.caption, book: book) {
                                IPAPlayButton(request: request, compact: true)
                            }
                        }
                    }
                    if let raw = group.commonReading {
                        RimeReading(raw: raw, book: book, inButton: true)
                    }
                    if ancient || group.characters.count > 1 {
                        let words = ancient ? group.characters[...] : group.characters.dropFirst(group.characters.first == group.head ? 1 : 0)
                        RimeText(words.prefix(8).joined(separator: " ") + (words.count > 8 ? " …" : ""), size: 15)
                            .font(.subheadline).foregroundStyle(ancient ? Color.primary : Color.secondary).lineLimit(2).allowsHitTesting(false)
                    } else if let note = group.notes.first, !note.isEmpty {
                        RimeText(note, size: 15).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).allowsHitTesting(false)
                    }
                }
            }
            Spacer(minLength: 0)
            if group.guangyun == nil && book != "古音匯纂" {
                Text(ui("\(group.characters.count) 字")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false).allowsHitTesting(false)
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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
