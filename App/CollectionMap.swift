import SwiftUI

// Build independent snapshots so opening a collection never changes search selections.
enum CollectionMap {
    static func schemes(_ custom: CustomLanguageSchemes, roots: Set<String>, tables: [TablePackage]) -> [DialectPoint] {
        let branches = custom.branchNames(roots)
        let indices = custom.schemes.indices.filter { branches.contains(custom.schemes[$0].name) }.sorted {
            let a = custom.schemes[$0].name.components(separatedBy: "－").count
            let b = custom.schemes[$1].name.components(separatedBy: "－").count
            return a == b ? $0 < $1 : a > b
        }
        var colors = [String: String]()
        var members = Set<String>()
        for i in indices {
            let scheme = custom.schemes[i]
            let inherited = custom.configuredColor(at: i)
            for language in scheme.languages where members.insert(language).inserted { colors[language] = scheme.languageColors?[language] ?? inherited }
        }
        return tables.compactMap { table in
            guard members.contains(table.name), var point = DialectPoint.make(table, grouping: .atlas) else { return nil }
            if let color = colors[table.name] { point.color = color }
            return point
        }
    }
    static func readings(_ entries: [SavedReading], tables: [TablePackage], grouping: TableGrouping, colors: [String: String]) -> [DialectPoint] {
        let grouped = Dictionary(grouping: entries, by: { $0.reading.language })
        return tables.compactMap { table in
            guard let saved = grouped[table.name] else { return nil }
            let lines = saved.map { item in
                let r = item.reading
                let pronunciation = ToneDisplay.text(r.pronunciation, table: table,
                    style: UserDefaults.standard.string(forKey: "toneStyle") ?? "baSheng",
                    pitch: UserDefaults.standard.string(forKey: "pitchStyle") ?? "curve")
                return r.characters + " " + pronunciation + (r.displayNote.isEmpty ? "" : " " + r.displayNote)
            }.joined(separator: "\n")
            guard var point = DialectPoint.make(table, grouping: grouping, reading: lines) else { return nil }
            if let color = colors[table.name] { point.color = color }
            point.voice = IPARequest(saved.map { $0.reading.pronunciation }.joined(separator: "\n"), table: table)
            point.copyText = lines
            return point
        }
    }
}
