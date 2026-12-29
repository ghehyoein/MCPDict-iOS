import SwiftUI
import CoreLocation

enum GuessKind { case character, language }
enum GuessRule: String, CaseIterable, Identifiable {
    case language = "猜方言", distance = "距離", province = "省級", city = "地級", county = "縣級", division = "方言片", subdivision = "方言小片"
    var id: String { rawValue }
}
enum GuessLogic {
    static func matchesLevel(_ value: String, _ level: String) -> Bool {
        if level.isEmpty { return true }
        let levels = Set(value.split(separator: ",").map(String.init))
        return level == "縣級" ? !levels.isDisjoint(with: ["縣級", "地級"]) : levels.contains(level)
    }
    static func isCharacter(_ value: Character) -> Bool {
        guard let scalar = value.unicodeScalars.first else { return false }
        let n = scalar.value
        return (0x3400...0x9FFF).contains(n) || (0xF900...0xFAFF).contains(n) || (0x20000...0x3347F).contains(n) || n == 0x3007
    }
    static func area(_ table: TablePackage, rule: GuessRule) -> String {
        let m = table.metadata ?? [:]
        let province = m["省"] ?? ""
        if province == "海外" { return "" }
        var parts = [province]
        let city = (m["市"] ?? "").replacingOccurrences(of: "/", with: "").trimmingCharacters(in: .whitespaces)
        if rule == .city || rule == .county {
            if !city.isEmpty { parts.append(city) }
            if rule == .county || (city.isEmpty && !["北京", "天津", "上海", "重慶"].contains(province)) {
                let county = (m["縣"] ?? "").replacingOccurrences(of: "/", with: "").trimmingCharacters(in: .whitespaces)
                if !county.isEmpty { parts.append(county) }
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "－")
    }
    static func division(_ table: TablePackage, rule: GuessRule, dictionary: Bool) -> String {
        let value = table.metadata?[dictionary ? "音典分區" : "地圖集二分區"] ?? ""
        return rule == .division ? String(value.split(separator: "－").first ?? "") : value
    }
    static func geography(from: TableLocation, to: TableLocation) -> (kilometers: Double, arrow: String) {
        let a = CLLocation(latitude: from.latitude, longitude: from.longitude)
        let b = CLLocation(latitude: to.latitude, longitude: to.longitude)
        let lat1 = from.latitude * .pi / 180, lat2 = to.latitude * .pi / 180
        let delta = (to.longitude - from.longitude) * .pi / 180
        let bearing = atan2(sin(delta) * cos(lat2), cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(delta)) * 180 / .pi
        let direction = Int(((bearing + 360).truncatingRemainder(dividingBy: 360) / 45).rounded()) % 8
        return (a.distance(from: b) / 1000, ["⬆️", "↗️", "➡️", "↘️", "⬇️", "↙️", "⬅️", "↖️"][direction])
    }
    static func won(_ guess: TablePackage, answer: TablePackage, rule: GuessRule, distanceKilometers: Double, dictionary: Bool) -> Bool {
        if guess.id == answer.id { return true }
        switch rule {
        case .language: return false
        case .distance:
            guard let a = guess.location, let b = answer.location else { return false }
            return geography(from: a, to: b).kilometers < distanceKilometers
        case .province, .city, .county:
            let key = area(answer, rule: rule)
            return !key.isEmpty && area(guess, rule: rule) == key
        case .division, .subdivision:
            let key = division(answer, rule: rule, dictionary: dictionary)
            return !key.isEmpty && division(guess, rule: rule, dictionary: dictionary) == key
        }
    }
}

enum GuessDistanceSettings {
    static let key = "guessDistanceKilometers"
    static func loadKilometers(defaults: UserDefaults = .standard) -> Double {
        if let value = defaults.object(forKey: key) as? NSNumber { return value.doubleValue }
        let previousLi = (defaults.object(forKey: "guessDiameter") as? NSNumber)?.doubleValue ?? 200
        let kilometers = previousLi / 2
        defaults.set(kilometers, forKey: key)
        return kilometers
    }
}

// Keep the table used for this clue after the round ends. The answer and
// active language are mutable, but playback must retain the original tone map.
struct GuessReadingHint {
    let characters: String?
    let raw: String
    let table: TablePackage?

    static func make(_ rows: [Reading], kind: GuessKind, table: TablePackage?) -> [Self] {
        DictionaryPronunciations.expanded(rows).compactMap { row in
            guard !row.pronunciation.isEmpty else { return nil }
            return Self(characters: kind == .language ? row.characters : nil,
                        raw: row.pronunciation, table: table)
        }
    }

    var voice: IPARequest { IPARequest(raw, table: table) }

    var reconstructionKey: String? {
        guard let table, let key = ReadingFormatEngine.key(for: table.name) else { return nil }
        switch key {
        case "mc_display", "zt_display", "zyyy_display": return key
        default: return nil
        }
    }

    func lines(preferences: ReadingFormatPreferences, style: String, pitch: String,
               playback: Bool) -> [RimeReadings.Line] {
        var parts = ReadingFormatEngine.shared.parts(raw, table: table, style: style, pitch: pitch,
                                                      preferences: preferences)
            ?? ToneDisplay.rawParts(raw, table: table, style: style, pitchStyle: pitch)
        if parts.last?.base == " " { parts.removeLast() }
        guard !parts.isEmpty else { return [] }
        if playback, let table, let key = reconstructionKey {
            return RimeReadings.lines(raw, table: table, formatted: parts, key: key)
        }
        return [.init(parts: parts, request: playback ? voice : nil)]
    }
}

private struct GuessReadingView: View {
    let hint: GuessReadingHint
    @Environment(\.ipaPlaybackEnabled) private var playback
    @AppStorage(ReadingFormatPreferences.key) private var formats = ""
    @AppStorage("toneStyle") private var style = "baSheng"
    @AppStorage("pitchStyle") private var pitch = "curve"

    var body: some View {
        let lines = hint.lines(preferences: .load(formats), style: style, pitch: pitch, playback: playback)
        HStack(spacing: 6) {
            if let characters = hint.characters { SystemText(characters) }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines) { line in
                    let label = line.parts.map { $0.base + $0.pitch + $0.tone }.joined()
                    let text = SystemText(label, parts: line.parts, smallerPitch: pitch == "number")
                        .fixedSize(horizontal: true, vertical: true)
                    HStack(spacing: 3) {
                        // Keep the button in view even for a very long transcription.
                        ViewThatFits(in: .horizontal) {
                            text
                            ScrollView(.horizontal, showsIndicators: false) { text }
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let request = line.request {
                            IPAPlayButton(request: request).fixedSize().layoutPriority(1)
                        }
                    }
                }
            }
        }
    }
}

private struct GuessLogEntry: View {
    let text: String
    let readings: [GuessReadingHint]

    var body: some View {
        if readings.isEmpty {
            SystemText(text)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(readings.enumerated()), id: \.offset) { i, clue in
                    if clue.reconstructionKey != nil {
                        // A source record may encode over a dozen reconstructions.
                        // Only play the one next to the button, including in past hints.
                        if i == 0 { SystemText(text) }
                        GuessReadingView(hint: clue)
                    } else {
                        SpokenText((i == 0 ? text : "") + clue.raw, voice: clue.voice)
                    }
                }
            }
        }
    }
}

struct GuessGameView: View {
    let kind: GuessKind
    @EnvironmentObject private var model: AppModel
    @AppStorage("colorScheme") private var palette = "atlas"
    @State private var rule = GuessRule.language
    @State private var difficulty = 0
    @State private var level = ""
    @State private var province = ""
    @State private var division = ""
    @AppStorage(GuessDistanceSettings.key) private var distanceKilometers = 100.0
    @AppStorage("guessHintDirection") private var hintDirection = true
    @AppStorage("guessHintDistance") private var hintDistance = true
    @State private var answerCharacter = ""
    @State private var answerTable: TablePackage?
    @State private var input = ""
    @AppStorage("gameLanguage") private var language = ""
    @FocusState private var inputFocused: Bool
    @State private var hint = ""
    @State private var log = [(text: String, readings: [GuessReadingHint])]()
    @State private var readings = [GuessReadingHint]()
    @State private var busy = false
    @State private var error: String?
    @State private var generation = 0
    @State private var lastGuess = ""
    private var tables: [TablePackage] { (model.installed?.tables ?? []).sorted { $0.fullName.localizedStandardCompare($1.fullName) == .orderedAscending } }
    private var dictionary: Bool { palette == "dictionary" }
    private var candidates: [TablePackage] {
        tables.filter { t in
            guard t.location?.valid == true else { return false }
            if !province.isEmpty && t.metadata?["省"] != province { return false }
            let parts = dictionary ? t.dictionary : t.atlas
            if !division.isEmpty && !parts.contains(division) { return false }
            if rule == .language && !level.isEmpty {
                let value = t.metadata?["行政區級別"] ?? ""
                if !GuessLogic.matchesLevel(value, level) { return false }
            }
            if [.province, .city, .county].contains(rule) && GuessLogic.area(t, rule: rule).isEmpty { return false }
            if [.division, .subdivision].contains(rule) && GuessLogic.division(t, rule: rule, dictionary: dictionary).isEmpty { return false }
            return true
        }
    }
    var body: some View {
        Form {
            Section {
                HStack {
                    Button(ui("出題")) { inputFocused = false; Task { await newGame() } }.disabled(busy)
                    Spacer()
                    Button(ui("答案")) { inputFocused = false; reveal() }
                }.buttonStyle(.borderless)
                if busy { ProgressView() }
                if let error { SystemText(error).foregroundStyle(.red) }
                HStack {
                TextField(ui(kind == .character ? "請輸入猜測的漢字" : "請輸入漢字"), text: $input).textFieldStyle(.roundedBorder).autocorrectionDisabled().focused($inputFocused)
                    .onSubmit { if kind == .character { checkCharacter() } }
                    .onChange(of: input) { _, _ in if kind == .character { checkCharacter() } }
                    Button(ui("提交")) { inputFocused = false; if kind == .character { checkCharacter() } else { Task { await readingHint() } } }
                        .buttonStyle(.borderless)
                }.listRowSeparator(.visible, edges: .bottom)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                if kind == .character {
                    Picker(ui("字形提示"), selection: $hint) {
                        Text(ui("選擇提示")).tag("")
                        ForEach(["總筆畫數", "首筆", "末筆", "部首", "結構"], id: \.self) { Text(ui($0)).tag($0) }
                    }.onChange(of: hint) { _, value in if !value.isEmpty { Task { await characterHint(value) } } }
                }
                SingleLanguageSelectionPanel(tables: tables, language: $language, state: model.gameLanguageSelection, entryID: "gameLanguageSelection", submitted: kind == .language ? { inputFocused = false; checkLanguage() } : nil, opened: { inputFocused = false })
                if kind == .character {
                    Button(ui("讀音提示")) { inputFocused = false; Task { await readingHint() } }
                }
            }
            if !readings.isEmpty {
                Section(ui("讀音提示")) {
                    ForEach(Array(readings.enumerated()), id: \.offset) { _, clue in
                        GuessReadingView(hint: clue)
                    }
                }
            }
            Section {
                ForEach(Array(log.enumerated()), id: \.offset) { _, line in
                    GuessLogEntry(text: line.text, readings: line.readings)
                }
            }
        }.appPageStyle().navigationTitle(ui(kind == .character ? "猜字" : "猜方言"))
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink {
                        Form {
                            if kind == .language { languageOptions }
                            else {
                                Picker(ui("難度"), selection: $difficulty) {
                                    Text(ui("隨機")).tag(0); Text(ui("簡單")).tag(1); Text(ui("普通")).tag(2); Text(ui("困難")).tag(3)
                                }
                            }
                        }.appPageStyle().navigationTitle(ui("設定")).navigationBarTitleDisplayMode(.inline)
                    } label: { Image(systemName: "gearshape") }.accessibilityIdentifier("gameSettings")
                }
            }
            .onAppear { distanceKilometers = GuessDistanceSettings.loadKilometers() }
            .task(id: input) { if kind == .language { await readingHint() } }
            .onChange(of: rule) { _, _ in Task { await newGame() } }
            .onChange(of: level) { _, _ in Task { await newGame() } }
            .onChange(of: language) { _, _ in
                if kind == .character { Task { await readingHint() } }
            }
    }
    private var languageOptions: some View {
        Section {
            Picker(ui("出題模式"), selection: $rule) { ForEach(GuessRule.allCases) { Text(ui($0.rawValue)).tag($0) } }
            Picker(ui("行政區級別"), selection: $level) {
                Text(ui("隨機")).tag(""); Text(ui("省會")).tag("省會"); Text(ui("地級")).tag("地級"); Text(ui("縣級")).tag("縣級")
            }
            Picker(ui("省"), selection: $province) {
                Text(ui("全部")).tag("")
                ForEach(Array(Set(tables.compactMap { $0.metadata?["省"] })).sorted(), id: \.self) { Text($0).tag($0) }
            }
            Picker(ui("分區"), selection: $division) {
                Text(ui("全部")).tag("")
                ForEach(Array(Set(tables.flatMap { dictionary ? $0.dictionary : $0.atlas })).sorted(), id: \.self) { Text($0).tag($0) }
            }
            if rule == .distance { VStack { Text("\(ui("距離"))：\(Int(distanceKilometers)) \(ui("公里"))"); Slider(value: $distanceKilometers, in: 5...100, step: 5) } }
            Toggle(ui("方向提示"), isOn: $hintDirection)
            Toggle(ui("距離提示"), isOn: $hintDistance)
        }
    }
    private func append(_ text: String, readings: [GuessReadingHint] = []) {
        log.insert((text, readings), at: 0)
    }
    @MainActor private func newGame() async {
        guard !busy else { return }
        busy = true; error = nil; log = []; readings = []; generation += 1
        answerCharacter = ""; answerTable = nil; hint = ""; lastGuess = ""
        defer { busy = false }
        do {
            if kind == .language {
                guard let table = candidates.randomElement() else { throw DictionaryFailure(message: ui("未找到符合條件的方言，請重新出題")) }
                answerTable = table
                append(ui("根據指定漢字的讀音或相對地理位置猜方言"))
                await readingHint()
            } else {
                let character = try await CharacterReferenceIndex.shared.guessCharacter(level: difficulty)
                answerCharacter = character
                let rows = try await model.repository.searchAllCharacters(character, language: "")
                guard let row = rows.randomElement() else { throw DictionaryFailure(message: ui("此字在已下載字表中沒有讀音")) }
                let table = model.table(named: row.language)
                readings = GuessReadingHint.make([row], kind: kind, table: table)
                append("\(ui("讀音提示"))：\(table?.fullName ?? row.language) ", readings: readings)
                if !language.isEmpty { await readingHint() }
            }
        } catch { self.error = error.localizedDescription; answerCharacter = ""; answerTable = nil }
    }
    private func checkCharacter() {
        guard !answerCharacter.isEmpty, let last = input.last, GuessLogic.isCharacter(last), String(last) != lastGuess else { return }
        lastGuess = String(last)
        if String(last) == answerCharacter { append(ui("答對了！恭喜！")); answerCharacter = "" }
        else { append("\(ui("不是"))：\(last)") }
    }
    private func checkLanguage() {
        guard let answer = answerTable, let guess = tables.first(where: { $0.name == language }), let a = guess.location, let b = answer.location else { return }
        let geo = GuessLogic.geography(from: a, to: b)
        var message = hintDirection ? geo.arrow : ""
        if hintDistance { message += String(format: " %.1f %@ (%.1f%%)", geo.kilometers, ui("公里"), 100 - geo.kilometers / 52) }
        append(message + " " + guess.fullName)
        if GuessLogic.won(guess, answer: answer, rule: rule, distanceKilometers: distanceKilometers, dictionary: dictionary) {
            append(ui("答對了！恭喜！") + " " + answer.fullName); answerTable = nil
        } else { append(ui("不是") + " " + guess.fullName) }
    }
    private func reveal() {
        let answer = kind == .character ? answerCharacter : answerTable?.fullName ?? ""
        if !answer.isEmpty { append(ui("答案") + "：" + answer) }
        answerCharacter = ""; answerTable = nil
    }
    @MainActor private func readingHint() async {
        let query = kind == .character ? answerCharacter : input
        let lang = kind == .character ? language : answerTable?.name ?? ""
        let revision = generation
        guard !query.isEmpty, !lang.isEmpty else { return }
        do {
            var rows = try await model.repository.searchAllCharacters(query, language: lang)
            if rows.isEmpty { rows = try await model.repository.searchAllCharacters(CharacterVariants.expand(query).joined(), language: lang) }
            guard !Task.isCancelled, revision == generation, query == (kind == .character ? answerCharacter : input), lang == (kind == .character ? language : answerTable?.name ?? "") else { return }
            let table = kind == .language ? answerTable : model.table(named: lang)
            readings = GuessReadingHint.make(rows, kind: kind, table: table)
            if kind == .character && !readings.isEmpty {
                append((table?.fullName ?? lang) + "：", readings: readings)
            }
            if readings.isEmpty { append(ui("此字在已下載字表中沒有讀音")) }
        } catch { self.error = error.localizedDescription }
    }
    @MainActor private func characterHint(_ key: String) async {
        let answer = answerCharacter
        guard !answer.isEmpty else { return }
        do {
            let reference = try await CharacterReferenceIndex.shared.lookup(answer)
            guard answer == answerCharacter else { return }
            var value = ""
            switch key {
            case "總筆畫數": value = reference.values[key] ?? ""
            case "首筆", "末筆":
                let strokes = reference.values["五筆畫"] ?? ""
                if let c = key == "首筆" ? strokes.first : strokes.last, let index = c.wholeNumberValue, (1...5).contains(index) { value = ["橫", "豎", "撇", "捺", "折"][index - 1] }
            case "部首":
                if let radical = reference.values["部首餘筆"] {
                    value = radical.dropFirst() == "0" ? ui("這個字就是部首") : String(radical.prefix(1))
                }
            case "結構":
                if let first = reference.values["字形描述"]?.first { value = "⿰⿱⿲⿳⿴⿵⿶⿷⿸⿹⿺⿻⿼⿽㇯".contains(first) ? String(first) : ui("獨體字") }
            default: break
            }
            append(ui(key) + "：" + (value.isEmpty ? ui("缺資料") : value))
        } catch { self.error = error.localizedDescription }
    }
}
struct GuessLanguagePicker: View {
    let tables: [TablePackage]
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    var body: some View {
        List {
            ForEach(tables.filter { query.isEmpty || ($0.fullName + $0.name).localizedCaseInsensitiveContains(query) }) { table in
                Button { selection = table.name; dismiss() } label: { LanguageBadge(name: table.fullName, table: table) }
            }
        }.appPageStyle().searchable(text: $query).navigationTitle(ui("選擇語言"))
    }
}
