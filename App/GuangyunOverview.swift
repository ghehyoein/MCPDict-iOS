import Foundation

enum GyField: String, CaseIterable {
    case she = "攝", rhyme = "韻", initial = "聲母", openness = "開合", division = "等", subclass = "重紐", tone = "聲調"
}

struct GyGroup: Decodable, Identifiable {
    let number, title, fanqie, position, she, rhyme, initial, openness, division, subclass, tone: String
    let characters, notes: [String]
    var id: [String] { [number, position, title, fanqie, she] }
    var label: String { [characters.first ?? "", fanqie, position].joined(separator: " · ") }
    func matches(_ reading: GyGroup, fields: Set<GyField>) -> Bool {
        fields.allSatisfy { value($0) == reading.value($0) }
    }
    func value(_ field: GyField) -> String {
        switch field {
        case .she: return she
        case .rhyme: return rhyme
        case .initial: return initial
        case .openness: return openness
        case .division: return division
        case .subclass: return subclass
        case .tone: return tone
        }
    }
}

struct GyIndex {
    let groups: [GyGroup]
    let sheOrder: [String]
    var byCharacter: [String: [Int]] = [:]

    init(groups: [GyGroup]) {
        self.groups = groups
        sheOrder = Self.ordered(groups.map(\.she))
        for (i, group) in groups.enumerated() {
            var keys = Set(group.characters)
            // The source also uses annotated headwords such as 淞〈凇〉 and ｛婔｝.
            for word in group.characters where word.contains("〈") || word.hasPrefix("｛") {
                keys.formUnion(word.components(separatedBy: CharacterSet(charactersIn: "〈〉｛｝")).filter { !$0.isEmpty })
            }
            for key in keys { byCharacter[key, default: []].append(i) }
        }
    }
    static func ordered(_ strings: [String]) -> [String] {
        var seen = Set<String>()
        return strings.filter { seen.insert($0).inserted }
    }
    static func loadGroups() throws -> [GyGroup] {
        guard let url = Bundle.main.url(forResource: "guangyun-overview", withExtension: "json", subdirectory: "BundledTables") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode([GyGroup].self, from: Data(contentsOf: url))
    }
    static func load() throws -> Self {
        try Self(groups: loadGroups())
    }
    func matching(_ reading: GyGroup, fields: Set<GyField>) -> [GyGroup] {
        groups.filter { $0.matches(reading, fields: fields) }
    }
    func readings(_ word: String) -> [Int] {
        if let exact = byCharacter[word] { return exact }
        guard word.count == 1 else { return [] }
        return Set(CharacterVariants.pickerChoices(word).flatMap { byCharacter[$0] ?? [] }).sorted()
    }
}
