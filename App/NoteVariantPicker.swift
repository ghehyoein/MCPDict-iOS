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
        let grouping = defaults.string(forKey: "grouping." + namespace + "." + kind).flatMap(TableGrouping.init(rawValue:)) ?? .atlas
        let schemes = kind == MapSearchKind.custom.rawValue ? defaults.data(forKey: "customSchemes." + namespace)
            .flatMap { try? JSONDecoder().decode(CustomLanguageSchemes.self, from: $0) } : nil
        return ranks(tables, grouping: grouping, schemes: schemes)
    }

    static func ranks(_ tables: [TablePackage], grouping: TableGrouping, schemes: CustomLanguageSchemes?) -> [String: Int] {
        let key = grouping == .dictionary ? "音典排序" : "地圖集二排序"
        // Read each potentially large metadata dictionary once per table.
        struct Entry {
            let name, primary, sequence: String
            let historical: Bool
        }
        var ordered = tables.map { table in
            Entry(name: table.name, primary: table.metadata?[key] ?? "",
                  sequence: table.metadata?["音典排序"] ?? "",
                  historical: table.atlas.first == "歷史音" || table.dictionary.first == "歷史音")
        }.sorted {
            let a = $0.primary, b = $1.primary
            if a.isEmpty != b.isEmpty { return !a.isEmpty }
            return a == b ? $0.name < $1.name : a < b
        }
        // Atlas gives the primary historical tables the same "A" code. Use
        // their upstream MCPDict sequence, not their names, to break that tie.
        // Replace only historical slots so all other language ranks stay intact.
        let historicalIndices = ordered.indices.filter {
            ordered[$0].historical
        }
        let historical = historicalIndices.map { ordered[$0] }.sorted {
            let a = $0.sequence, b = $1.sequence
            if a.isEmpty != b.isEmpty { return !a.isEmpty }
            return a == b ? $0.name < $1.name : a < b
        }
        for (index, table) in zip(historicalIndices, historical) { ordered[index] = table }
        var ranks = [String: Int](minimumCapacity: ordered.count)
        if let schemes {
            for name in schemes.orderedLanguages(root: schemes.current, unique: true, fallbackOrder: ordered.map(\.name)) {
                ranks[name] = ranks.count
            }
        }
        for table in ordered where ranks[table.name] == nil { ranks[table.name] = ranks.count }
        return ranks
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
