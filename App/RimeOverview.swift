import SwiftUI

struct RimeIndex {
    struct Section: Decodable {
        let label: String
        let characters: [String]
        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            label = try row.decode(String.self)
            characters = try row.decode([String].self)
        }
    }
    struct Heading: Decodable {
        let name: String
        let sections: [Section]
        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            name = try row.decode(String.self)
            sections = try row.decode([Section].self)
        }
    }
    let headings: [Heading]
    // Canonically equivalent compatibility ideographs can be distinct
    // headwords in the source (e.g. 黹 and 黹 in 西儒耳目資).
    private var reverse: [Data: [Int]] = [:]

    init(book: String) throws {
        guard let url = Bundle.main.url(forResource: "rimes-" + book, withExtension: "json", subdirectory: "BundledTables")
        else { throw CocoaError(.fileNoSuchFile) }
        headings = try JSONDecoder().decode([Heading].self, from: Data(contentsOf: url))
        for (index, heading) in headings.enumerated() {
            for section in heading.sections {
                for char in section.characters {
                    let key = Data(char.utf8)
                    if reverse[key]?.last != index { reverse[key, default: []].append(index) }
                }
            }
        }
    }

    func matches(_ word: String) -> [Int] {
        if let exact = reverse[Data(word.utf8)] { return exact }
        guard word.count == 1 else { return [] }
        return Set(CharacterVariants.pickerChoices(word).flatMap { reverse[Data($0.utf8)] ?? [] }).sorted()
    }
}

enum RimeCategory: String, CaseIterable {
    case historical = "通語歷史音"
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

struct RimeOverview: View {
    @State private var book = "廣韻"
    @State private var input = ""
    @State private var submitted = ""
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
                if !submitted.isEmpty {
                    Button(ui("清除")) { input = ""; submit() }
                }
            }.padding(.horizontal)
            if book == "廣韻" {
                GuangyunOverview(submitted: submitted)
            } else {
                RimeBrowser(book: book, submitted: submitted).id(book)
            }
        }.appPageStyle().navigationTitle(ui("韻書總覽"))
    }

    private func submit() {
        focused = false
        submitted = input.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct RimeBrowser: View {
    let book: String
    let submitted: String
    @State private var index: RimeIndex?
    @State private var selected = 0
    @State private var matches = [Int]()
    @State private var failure: String?

    var body: some View {
        List {
            if let index {
                if !submitted.isEmpty && matches.isEmpty {
                    Text(ui("未收此字"))
                } else {
                    Picker(ui("韻部"), selection: $selected) {
                        ForEach(submitted.isEmpty ? Array(index.headings.indices) : matches, id: \.self) { i in
                            Text(index.headings[i].name).tag(i)
                        }
                    }.pickerStyle(.menu).accessibilityIdentifier("rimeHeading")
                        .accessibilityValue(index.headings.indices.contains(selected) ? index.headings[selected].name : "")
                    if index.headings.indices.contains(selected) {
                        let heading = index.headings[selected]
                        ForEach(heading.sections.indices, id: \.self) { i in
                            let section = heading.sections[i]
                            Section {
                                ForEach(0..<((section.characters.count + 95) / 96), id: \.self) { row in
                                    Text(section.characters.dropFirst(row * 96).prefix(96).joined(separator: " "))
                                        .textSelection(.enabled)
                                }
                            } header: {
                                Text(section.label.isEmpty ? heading.name : heading.name + " · " + section.label)
                            }
                        }
                    }
                }
                if book == "王力" || book == "李方桂" {
                    Text("中央研究院 · 小學堂 · 先秦_" + book + "系統").font(.footnote).foregroundStyle(.secondary)
                }
            } else if let failure { Text(failure) } else { ProgressView() }
        }.appPageStyle()
        .task {
            guard index == nil else { return }
            do {
                let value = try await Task.detached { try RimeIndex(book: book) }.value
                guard !Task.isCancelled else { return }
                index = value
            } catch { failure = error.localizedDescription }
        }
        .onChange(of: submitted) { if let index { lookup(index) } }
        .onChange(of: index != nil) { if let index { lookup(index) } }
    }

    private func lookup(_ index: RimeIndex) {
        matches = submitted.isEmpty ? [] : index.matches(submitted)
        selected = matches.first ?? 0
    }
}
