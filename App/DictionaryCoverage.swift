import SwiftUI

struct DictionaryPointMatches: Equatable {
    let count: Int
    let missing: [String]

    init(scope: [String], hits: Set<String>) {
        missing = scope.filter { !hits.contains($0) }
        count = scope.count - missing.count
    }
}

// Freeze the submitted selection alongside the rows. Draft selector changes
// must not turn an unsearched language into a miss. Keep one complement for
// the whole query and compute only the active character's complement on demand.
struct DictionaryCoverage {
    let names: [String]
    let all: DictionaryPointMatches

    init(scope: [String], ranks: [String: Int], rows: [Reading]) throws {
        var hits = Set<String>()
        var last: String?
        for offset in rows.indices {
            if offset.isMultiple(of: 1024) { try Task.checkCancellation() }
            let language = rows[offset].language
            if language != last {
                hits.insert(language)
                last = language
            }
        }
        var seen = Set<String>(), unranked = [String]()
        var ranked = [String?](repeating: nil, count: ranks.count)
        for name in scope where seen.insert(name).inserted {
            if let rank = ranks[name], ranked.indices.contains(rank), ranked[rank] == nil {
                ranked[rank] = name
            } else {
                unranked.append(name)
            }
        }
        names = ranked.compactMap { $0 } + unranked
        all = DictionaryPointMatches(scope: names, hits: hits)
    }

    func matches(for groups: [CharacterReadingGroup]) -> DictionaryPointMatches {
        DictionaryPointMatches(scope: names, hits: Set(groups.lazy.map(\.language)))
    }
}

// Keep layout work bounded even when every downloaded language is missing.
// The parent List realizes only the visible blocks of badges.
struct MissingDictionaryPoints: View {
    let names: [String]
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let blockSize = 16
        ForEach(0..<((names.count + blockSize - 1) / blockSize), id: \.self) { block in
            let start = block * blockSize
            WrappingInformationLayout {
                ForEach(names[start...].prefix(blockSize), id: \.self) { name in
                    Button { model.tableDetail = model.table(named: name) } label: {
                        LanguageBadge(name: name, table: model.table(named: name))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("dictionary-missing-" + name)
                }
            }
        }
    }
}
