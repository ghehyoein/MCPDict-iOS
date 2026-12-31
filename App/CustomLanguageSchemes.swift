import SwiftUI

// Mirrors osfans/MCPDict Pref's ordered scheme store and full-width hierarchy separator.
struct CustomLanguageSchemes: Codable, Equatable {
    struct MemberRecord: Codable, Equatable {
        var language: String
        var color: String?
        var position: Int
    }
    struct Scheme: Codable, Equatable, Identifiable {
        var name: String
        var languages: Set<String> {
            didSet {
                guard !oldValue.isSubset(of: languages) else { return }
                records = records?.filter { languages.contains($0.language) }
                languageColors = languageColors?.filter { languages.contains($0.key) }
            }
        }
        var colorHex: String? = nil
        var languageColors: [String: String]? = nil
        var records: [MemberRecord]? = nil
        var inheritsColor: Bool? = nil
        var orderedRecords: [MemberRecord] {
            let stored = (records ?? []).filter { languages.contains($0.language) }
            let extra = languages.subtracting(stored.map(\.language))
            return stored + extra.sorted().map { MemberRecord(language: $0, color: languageColors?[$0], position: .max) }
        }
        var id: String { name }
    }
    var schemes: [Scheme]
    var current: String
    var scope = ""
    var colorByScheme = false
    var paletteScheme: String? = nil
    init(legacy: Set<String> = []) {
        current = "默認方案"; schemes = [Scheme(name: current, languages: legacy)]
    }
    static func normalize(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "[-/／ 　]", with: "－", options: .regularExpression)
    }
    var parents: [String] {
        var result = Set<String>()
        for scheme in schemes {
            let parts = scheme.name.components(separatedBy: "－")
            if parts.count > 1 { for i in 1..<parts.count { result.insert(parts.prefix(i).joined(separator: "－")) } }
        }
        return result.sorted()
    }
    var members: Set<String> {
        get { schemes.first { $0.name == current }?.languages ?? [] }
        set { if let i = schemes.firstIndex(where: { $0.name == current }) { schemes[i].languages = newValue } }
    }
    var selected: Set<String> {
        let included = scope.isEmpty ? schemes.filter { $0.name == current || $0.name.hasPrefix(current + "－") } :
            schemes.filter { scope == "ALL" || $0.name == scope || $0.name.hasPrefix(scope + "－") }
        return included.reduce(into: Set<String>()) { $0.formUnion($1.languages) }
    }
    func classificationPaths(for tables: [TablePackage]) -> [String: [[String]]] {
        // A point may occur in several branches. Preserve their scheme order.
        var byName = [String: [[String]]]()
        for scheme in schemes where !scheme.languages.isEmpty {
            let path = scheme.name.components(separatedBy: "－")
            for name in scheme.languages { byName[name, default: []].append(path) }
        }
        var paths = [String: [[String]]]()
        for table in tables { paths[table.id] = byName[table.name] ?? [[]] }
        return paths
    }
    mutating func selectCurrent(_ names: Set<String>) {
        let branch = schemes.indices.filter { schemes[$0].name == current || schemes[$0].name.hasPrefix(current + "－") }
        for i in branch { schemes[i].languages.formIntersection(names) }
        let assigned = branch.reduce(into: Set<String>()) { $0.formUnion(schemes[$1].languages) }
        if let root = schemes.firstIndex(where: { $0.name == current }) { schemes[root].languages.formUnion(names.subtracting(assigned)) }
    }
    mutating func create(_ raw: String) -> Bool {
        let name = Self.normalize(raw)
        guard !name.isEmpty, !name.components(separatedBy: "－").contains(""), !schemes.contains(where: { $0.name == name }) else { return false }
        retainColors()
        schemes.append(Scheme(name: name, languages: [])); current = name; return true
    }
    mutating func rename(_ raw: String, scheme: String? = nil) -> Bool {
        let name = Self.normalize(raw)
        let old = scheme ?? current
        let selected = current
        guard !name.isEmpty, !name.components(separatedBy: "－").contains(""), schemes.contains(where: { $0.name == old }),
              name == old || !name.hasPrefix(old + "－") else { return false }
        let renamed = schemes.map { scheme -> String in
            scheme.name == old ? name : scheme.name.hasPrefix(old + "－") ? name + String(scheme.name.dropFirst(old.count)) : scheme.name
        }
        guard Set(renamed).count == renamed.count else { return false }
        for i in schemes.indices { schemes[i].name = renamed[i] }
        if scope == old || scope.hasPrefix(old + "－") { scope = name + String(scope.dropFirst(old.count)) }
        if let paletteScheme, paletteScheme == old || paletteScheme.hasPrefix(old + "－") {
            self.paletteScheme = name + String(paletteScheme.dropFirst(old.count))
        }
        current = selected == old || selected.hasPrefix(old + "－") ? name + String(selected.dropFirst(old.count)) : selected
        validateScope(); return true
    }
    mutating func move(_ branch: String, under parent: String?) -> Bool {
        if let parent {
            guard schemes.contains(where: { $0.name == parent }), !Self.belongs(parent, to: [branch]) else { return false }
        }
        let leaf = branch.components(separatedBy: "－").last ?? branch
        return rename(parent.map { $0 + "－" + leaf } ?? leaf, scheme: branch)
    }

    mutating func delete() -> Bool {
        guard schemes.count > 1 else { return false }
        retainColors()
        schemes.removeAll { $0.name == current }; current = schemes[0].name; validateScope(); return true
    }
    // Check path ancestors in a set, rather than scanning every selected root.
    static func belongs(_ name: String, to roots: Set<String>) -> Bool {
        if roots.contains(name) { return true }
        for separator in name.indices where name[separator] == "－" {
            if roots.contains(String(name[..<separator])) { return true }
        }
        return false
    }
    func branchNames(_ roots: Set<String>) -> Set<String> {
        Set(schemes.lazy.filter { Self.belongs($0.name, to: roots) }.map(\.name))
    }
    @discardableResult mutating func removeBranches(_ roots: Set<String>) -> Bool {
        let removed = branchNames(roots)
        guard !removed.isEmpty, removed.count < schemes.count else { return false }
        retainColors()
        schemes.removeAll { removed.contains($0.name) }
        if removed.contains(current) { current = schemes[0].name }
        validateScope()
        return true
    }
    @discardableResult mutating func duplicateBranches(_ names: Set<String>, suffix: String) -> Set<String> {
        retainColors()
        let roots = names.filter { name in !names.contains { $0 != name && name.hasPrefix($0 + "－") } }.sorted()
        var copies = Set<String>()
        for root in roots {
            let branch = schemes.filter { $0.name == root || $0.name.hasPrefix(root + "－") }
            guard !branch.isEmpty else { continue }
            var number = 1
            var destination: String
            repeat {
                destination = root + "（" + suffix + (number == 1 ? "" : "\(number)") + "）"
                number += 1
            } while schemes.contains { $0.name == destination || $0.name.hasPrefix(destination + "－") }
            schemes.append(contentsOf: branch.map {
                Scheme(name: destination + String($0.name.dropFirst(root.count)), languages: $0.languages, colorHex: $0.colorHex, languageColors: $0.languageColors, records: $0.records, inheritsColor: $0.inheritsColor)
            })
            copies.insert(destination)
        }
        return copies
    }
    private mutating func validateScope() {
        if !scope.isEmpty && scope != "ALL" && !parents.contains(scope) { scope = "" }
        if let paletteScheme, branchNames([paletteScheme]).isEmpty { self.paletteScheme = nil }
    }
    func paletteColors() -> [String: String] {
        guard let root = paletteScheme else { return [:] }
        let indices = schemes.indices.filter { schemes[$0].name == root || schemes[$0].name.hasPrefix(root + "－") }
            .sorted {
                let a = schemes[$0].name.components(separatedBy: "－").count
                let b = schemes[$1].name.components(separatedBy: "－").count
                return a == b ? $0 < $1 : a > b
            }
        var colors = [String: String]()
        for i in indices {
            let hex = configuredColor(at: i)
            for language in schemes[i].languages where colors[language] == nil { colors[language] = schemes[i].languageColors?[language] ?? hex }
        }
        return colors
    }
    func color(for language: String) -> String {
        let candidates: [Int]
        if scope.isEmpty { candidates = schemes.indices.filter { schemes[$0].name == current } }
        else if scope != "ALL" { candidates = schemes.indices.filter { schemes[$0].name.hasPrefix(scope + "－") } }
        else { candidates = [] }
        guard let index = (candidates + Array(schemes.indices)).first(where: { schemes[$0].languages.contains(language) }) else { return "#808080" }
        return schemes[index].languageColors?[language] ?? color(at: index)
    }
    func color(at index: Int) -> String {
        configuredColor(at: index) ?? schemes[index].colorHex.flatMap(Self.validColor) ?? Self.defaultColor(index)
    }
    func configuredColor(at index: Int) -> String? {
        var i = index
        while schemes[i].inheritsColor == true {
            var path = schemes[i].name.components(separatedBy: "－")
            path.removeLast()
            guard !path.isEmpty, let parent = schemes.firstIndex(where: { $0.name == path.joined(separator: "－") }) else { return nil }
            i = parent
        }
        return schemes[i].colorHex.flatMap(Self.validColor) ?? Self.defaultColor(i)
    }
    static func validColor(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let hex = value.hasPrefix("#") ? value : "#" + value
        return hex.range(of: "^#[0-9A-F]{6}$", options: .regularExpression) == nil ? nil : hex
    }
    mutating func retainColors() {
        for i in schemes.indices where schemes[i].colorHex == nil {
            schemes[i].colorHex = color(at: i)
        }
    }
    private static func defaultColor(_ index: Int) -> String {
        let vivid = ["#B71C1C", "#0D47A1", "#1B5E20", "#E65100", "#4A148C", "#006064", "#880E4F", "#3E2723"]
        if index < vivid.count { return vivid[index] }
        let i = index - vivid.count
        var hue = (i * 47 + (i / 7) * 19) % 360
        if (45...75).contains(hue) { hue = (hue + 40) % 360 }
        let color = UIColor(hue: CGFloat(hue) / 360, saturation: 0.78, brightness: 0.62, alpha: 1)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

struct CustomSchemeControls: View {
    @ObservedObject var state: LanguageSelectionState
    var body: some View {
        HStack {
            Text(ui("方案")).foregroundStyle(Color.primary)
            Spacer(minLength: 8)
            Picker(ui("方案"), selection: $state.custom.current) {
                ForEach(state.custom.schemes) { Text($0.name == "默認方案" ? ui("默認方案") : $0.name).tag($0.name) }
            }.labelsHidden().pickerStyle(.menu).accessibilityIdentifier("customSchemePicker")
        }.onAppear { state.custom.scope = "" }
    }
}

extension CustomLanguageSchemes {
    // Legacy and checkbox-only memberships have no user-defined order.
    // Only persisted records can override the normal dictionary sequence.
    func orderedLanguages(root: String, unique: Bool, fallbackOrder: [String]? = nil) -> [String] {
        var records = [MemberRecord]()
        var implicit = [String: Int]()
        for scheme in schemes where Self.belongs(scheme.name, to: [root]) {
            var remaining = scheme.languages
            for record in scheme.records ?? [] where scheme.languages.contains(record.language) {
                records.append(record)
                remaining.remove(record.language)
            }
            for name in remaining { implicit[name, default: 0] += 1 }
        }
        var seen = Set<String>()
        var names = [String]()
        for row in records.sorted(by: { $0.position < $1.position }) {
            if !unique || seen.insert(row.language).inserted { names.append(row.language) }
        }
        // One language may occur in several subgroups, or have multiple
        // pronunciation groups in the input. Expand memberships only once.
        if !implicit.isEmpty {
            for name in fallbackOrder ?? implicit.keys.sorted() {
                guard let count = implicit.removeValue(forKey: name) else { continue }
                if !unique { names.append(contentsOf: repeatElement(name, count: count)) }
                else if seen.insert(name).inserted { names.append(name) }
            }
        }
        return names
    }

    mutating func setRecords(_ rows: [MemberRecord], in index: Int) {
        schemes[index].records = rows
        schemes[index].languages = Set(rows.map(\.language))
        var first = Set<String>(), overrides = [String: String]()
        for row in rows where first.insert(row.language).inserted {
            if let hex = row.color { overrides[row.language] = hex }
        }
        schemes[index].languageColors = overrides.isEmpty ? nil : overrides
    }
}

extension CustomLanguageSchemes {
    func inDisplayOrder<T>(_ values: [T], language: (T) -> String, unique: Bool) -> [T] {
        let grouped = Dictionary(grouping: values, by: language)
        let order = orderedLanguages(root: current, unique: unique, fallbackOrder: values.map(language))
        let included = Set(order)
        return order.flatMap { grouped[$0] ?? [] } + values.filter { !included.contains(language($0)) }
    }
}
