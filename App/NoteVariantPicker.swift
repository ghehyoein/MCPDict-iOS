import SwiftUI

struct NoteVariantPicker: View {
    let query: String
    let select: (String) -> Void
    @State private var choices = [[String]]()
    var body: some View {
        let inputCharacters = Array(query)
        ScrollView(.horizontal) {
            LazyHStack {
                ForEach(Array(choices.enumerated()), id: \.offset) { index, variants in
                    ForEach(variants, id: \.self) { variant in
                        Button {
                            var characters = query.map(String.init)
                            guard characters.indices.contains(index) else { return }
                            characters[index] = variant
                            select(characters.joined())
                        } label: { GlyphChoiceText(variant) }.buttonStyle(.bordered)
                            .tint(inputCharacters.indices.contains(index) && String(inputCharacters[index]) == variant ? AppAccent.color : .gray)
                    }
                    if index + 1 < choices.count { Divider().frame(height: 24) }
                }
            }
        }.fixedSize(horizontal: false, vertical: true).task(id: query) {
            let input = query
            let expanded = await Task.detached { input.map { CharacterVariants.pickerChoices(String($0)) } }.value
            if !Task.isCancelled { choices = expanded }
        }.accessibilityIdentifier("noteInputVariants")
    }
}

enum ResultOrdering {
    static func ranks(_ tables: [TablePackage], namespace: String, defaults: UserDefaults = .standard) -> [String: Int] {
        let kind = defaults.string(forKey: "selectionMode." + namespace) ?? MapSearchKind.language.rawValue
        if kind == MapSearchKind.custom.rawValue, let data = defaults.data(forKey: "customSchemes." + namespace),
           let schemes = try? JSONDecoder().decode(CustomLanguageSchemes.self, from: data) {
            let names = schemes.orderedLanguages(root: schemes.current, unique: true)
            return Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, $0.offset) })
        }
        let grouping = defaults.string(forKey: "grouping." + namespace + "." + kind) ?? TableGrouping.atlas.rawValue
        let key = grouping == TableGrouping.dictionary.rawValue ? "音典排序" : "地圖集二排序"
        var ordered = tables.sorted {
            let a = $0.metadata?[key] ?? "", b = $1.metadata?[key] ?? ""
            if a.isEmpty != b.isEmpty { return !a.isEmpty }
            return a == b ? $0.name < $1.name : a < b
        }
        // Atlas gives the primary historical tables the same "A" code. Use
        // their upstream MCPDict sequence, not their names, to break that tie.
        // Replace only historical slots so all other language ranks stay intact.
        let historicalIndices = ordered.indices.filter {
            ordered[$0].atlas.first == "歷史音" || ordered[$0].dictionary.first == "歷史音"
        }
        let historical = historicalIndices.map { ordered[$0] }.sorted {
            let a = $0.metadata?["音典排序"] ?? "", b = $1.metadata?["音典排序"] ?? ""
            if a.isEmpty != b.isEmpty { return !a.isEmpty }
            return a == b ? $0.name < $1.name : a < b
        }
        for (index, table) in zip(historicalIndices, historical) { ordered[index] = table }
        return Dictionary(ordered.enumerated().map { ($0.element.name, $0.offset) }, uniquingKeysWith: min)
    }
    static func sorted(_ rows: [Reading], ranks: [String: Int]) -> [Reading] {
        guard rows.count > 1, !ranks.isEmpty else { return rows }
        // ranks() produces contiguous indices. Preserve SQL order inside a
        // language (including prefix matches) and among all unranked rows.
        var buckets = Array(repeating: [Int](), count: ranks.count + 1)
        for (i, row) in rows.enumerated() {
            let rank = ranks[row.language] ?? ranks.count
            guard buckets.indices.contains(rank) else {
                // Imported sparse ranks are not array indices.
                return rows.sorted { (ranks[$0.language] ?? Int.max) < (ranks[$1.language] ?? Int.max) }
            }
            buckets[rank].append(i)
        }
        var sorted = [Reading]()
        sorted.reserveCapacity(rows.count)
        for bucket in buckets { for i in bucket { sorted.append(rows[i]) } }
        return sorted
    }
}
