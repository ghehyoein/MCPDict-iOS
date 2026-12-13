import SwiftUI

struct PhoneticArrangement: View {
    let rows: [Reading]
    let byInitial: Bool
    @EnvironmentObject private var model: AppModel
    @State private var sections = [SectionData]()
    @State private var error: String?
    private struct Key: Equatable {
        let rows: [Reading]
        let initial: Bool
    }
    private struct Match: Decodable {
        let index: Int
        let group, base, tone: String
    }
    private struct Bucket: Hashable {
        let base, tone: String
    }
    private struct SectionData {
        let title: String
        let buckets: [(Bucket, [Reading])]
    }
    var body: some View {
        Group {
            if let error { Text(error) }
            else if rows.isEmpty { Text(ui("沒有結果")) }
            else if sections.isEmpty { ProgressView() }
            ForEach(sections, id: \.title) { section in
                Text(section.title).font(.title3.bold()).frame(maxWidth: .infinity)
                ForEach(section.buckets, id: \.0) { bucket, readings in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            SystemText(bucket.base).font(.headline)
                            Text(bucket.tone + " (\(readings.count))").foregroundStyle(.secondary)
                        }
                        ForEach(Array(readings.enumerated()), id: \.offset) { _, reading in
                            HStack {
                                Button { model.tableDetail = model.table(named: reading.language) } label: {
                                    LanguageBadge(name: reading.language, table: model.table(named: reading.language))
                                }.buttonStyle(.borderless)
                                VStack(alignment: .leading) {
                                    if model.resultMode == .pronunciation { SystemText(reading.characters) }
                                    PronunciationView(raw: reading.pronunciation, table: model.table(named: reading.language), wrapReadings: true)
                                    if !reading.displayNote.isEmpty { SystemText(reading.displayNote, color: .secondaryLabel) }
                                }
                                Spacer()
                                DictionaryReadingActions(reading: reading)
                            }
                        }
                    }
                }
            }
        }.task(id: Key(rows: rows, initial: byInitial)) { await arrange() }
    }
    private func arrange() async {
        error = nil
        sections = []
        guard !rows.isEmpty else { return }
        let dialects = Set(rows.map(\.language)).map { name in
            ["label": name, "formatKey": ReadingFormatEngine.key(for: name) ?? "",
             "toneConfig": model.table(named: name)?.metadata?["聲調"] ?? ""]
        }
        let expanded = rows.flatMap { row in
            row.pronunciation.components(separatedBy: "\t").map {
                Reading(id: row.id, characters: row.characters, language: row.language, pronunciation: $0, note: row.note)
            }
        }
        do {
            let input: [String: Any] = ["kind": "arrangement", "byInitial": byInitial, "dialects": dialects,
                                        "rows": expanded.map { ["language": $0.language, "reading": $0.pronunciation] }]
            let data = try await NativeAnalysisEngine.run(JSONSerialization.data(withJSONObject: input))
            let matches = try JSONDecoder().decode([Match].self, from: data)
            try Task.checkCancellation()
            let groups = Dictionary(grouping: matches, by: \.group)
            sections = groups.keys.sorted().map { group in
                let buckets = Dictionary(grouping: groups[group]!) { Bucket(base: $0.base, tone: $0.tone) }
                let keys = buckets.keys.sorted { ($0.base, $0.tone) < ($1.base, $1.tone) }
                return SectionData(title: group, buckets: keys.map { key in
                    (key, buckets[key]!.map { expanded[$0.index] })
                })
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
