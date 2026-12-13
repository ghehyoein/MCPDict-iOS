import SwiftUI
import JavaScriptCore

struct PhoneticKey: Equatable {
    let revision, tables: Int
    let character: String
    let initial: Bool
}

struct PhoneticOutput {
    struct Item: Identifiable {
        let id: Int
        let reading: Reading
        let title: String?
        let base: String?
        let tone: String
        let count: Int
    }
    var key: PhoneticKey?
    var items = [Item]()
    var failure: String?
}

// One bounded cache for the current result. Switching between initial and final
// reuses the same syllable analysis. No JS or sorting on the main actor.
actor PhoneticSorter {
    private struct Match: Decodable {
        let group, final, base, tone: String
    }
    private struct Bucket: Hashable {
        let title, base, tone: String
    }
    private var cachedKey: PhoneticKey?
    private var expanded = [Reading]()
    private var matches = [Match]()

    func arrange(_ rows: [Reading], tables: [TablePackage], key: PhoneticKey) throws -> [PhoneticOutput.Item] {
        try Task.checkCancellation()
        if cachedKey?.revision != key.revision || cachedKey?.character != key.character || cachedKey?.tables != key.tables {
            cachedKey = nil
            matches = []
            expanded = []
            guard !rows.isEmpty else { return [] }
            let context = try NativeAnalysisEngine.makeContext()
            var configs = [String: String]()
            for table in tables { configs[table.name] = table.metadata?["聲調"] ?? "" }
            for row in rows {
                for part in row.pronunciation.components(separatedBy: "\t") {
                    expanded.append(Reading(id: row.id, characters: row.characters, language: row.language,
                                            pronunciation: part, note: row.note))
                }
            }
            for start in stride(from: 0, to: expanded.count, by: 256) {
                try Task.checkCancellation()
                let batch = expanded[start...].prefix(256)
                let parsed: [Match] = try autoreleasepool {
                    let languages = Set(batch.map(\.language)).map { name in
                        ["label": name, "formatKey": ReadingFormatEngine.key(for: name) ?? "", "toneConfig": configs[name] ?? ""]
                    }
                    let input: [String: Any] = ["kind": "arrangement", "byInitial": true, "dialects": languages,
                        "rows": batch.map { ["language": $0.language, "reading": $0.pronunciation] }]
                    let data = try NativeAnalysisEngine.evaluate(JSONSerialization.data(withJSONObject: input), in: context)
                    return try JSONDecoder().decode([Match].self, from: data)
                }
                guard parsed.count == batch.count else { throw DictionaryFailure(message: "Incomplete syllable analysis") }
                matches += parsed
            }
            cachedKey = key
        }
        try Task.checkCancellation()
        var groups = [Bucket: [Int]]()
        for (index, match) in matches.enumerated() {
            let bucket = Bucket(title: key.initial ? match.group : match.final, base: match.base, tone: match.tone)
            groups[bucket, default: []].append(index)
        }
        let keys = groups.keys.sorted { ($0.title, $0.base, $0.tone) < ($1.title, $1.base, $1.tone) }
        var result = [PhoneticOutput.Item]()
        result.reserveCapacity(matches.count)
        var previous: String?
        for bucket in keys {
            try Task.checkCancellation()
            guard let indices = groups[bucket] else { continue }
            for index in indices {
                result.append(.init(id: index, reading: expanded[index], title: bucket.title == previous ? nil : bucket.title,
                                    base: index == indices.first ? bucket.base : nil, tone: bucket.tone, count: indices.count))
                previous = bucket.title
            }
        }
        return result
    }
}

struct PhoneticRow: View {
    let item: PhoneticOutput.Item
    @EnvironmentObject private var model: AppModel
    var body: some View {
        let reading = item.reading
        let table = model.table(named: reading.language)
        VStack(alignment: .leading, spacing: 6) {
            if let title = item.title {
                Text(title).font(.title3.bold()).frame(maxWidth: .infinity).accessibilityIdentifier("phoneticGroup")
            }
            if let base = item.base {
                HStack {
                    SystemText(base).font(.headline)
                    Text(item.tone + " (\(item.count))").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button { model.tableDetail = table } label: {
                    LanguageBadge(name: reading.language, table: table)
                }.buttonStyle(.borderless)
                VStack(alignment: .leading) {
                    if model.resultMode == .pronunciation { SystemText(reading.characters) }
                    PronunciationView(raw: reading.pronunciation, table: table, wrapReadings: true)
                    if !reading.displayNote.isEmpty { SystemText(reading.displayNote, color: .secondaryLabel) }
                }
                Spacer()
                DictionaryReadingActions(reading: reading)
            }
        }
    }
}
