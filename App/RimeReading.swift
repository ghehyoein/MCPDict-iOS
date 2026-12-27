import SwiftUI

/// The rime index and its tone keys belong to the same bundled edition, even
/// if a user has removed or updated the corresponding dictionary tables.
enum RimeReadings {
    private static let tables: [String: TablePackage] = {
        guard let url = Bundle.main.url(forResource: "rime-tables", withExtension: "json",
                                        subdirectory: "BundledTables"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: TablePackage].self, from: data)) ?? [:]
    }()

    static func table(for book: String) -> TablePackage? {
        switch book {
        case "平水韻": return tables["廣韻"]
        case "荆音韻彙": return tables["1792宜興"]
        case "蘇州評彈音韻": return tables["蘇州評彈"]
        default: return tables[book]
        }
    }

    static func parts(_ raw: String, book: String, preferences: ReadingFormatPreferences,
                      style: String, pitch: String) -> [ToneDisplay.Part] {
        guard !raw.isEmpty else { return [] }
        if book == "鄭張尚芳" {
            return [.init(id: 0, base: raw, pitch: "", tone: "", stacked: false)]
        }
        guard let table = table(for: book) else { return [] }
        if let key = ReadingFormatEngine.key(for: table.name) {
            var preferences = preferences
            let engine = ReadingFormatEngine.shared
            if key == "mc_display", let spec = engine.specs.first(where: { $0.id == key }) {
                // The book already labels the position, headings and fanqie.
                // Only add the selected transcriptions and reconstructions.
                let choices = preferences.selected(spec)
                preferences.values[key] = choices.filter { (Int($0) ?? 200) < 200 }
            }
            guard var parts = engine.parts(raw, table: table, style: style, pitch: pitch,
                                           preferences: preferences) else { return [] }
            if parts.last?.base == " " { parts.removeLast() }
            if !parts.isEmpty && book == "平水韻" {
                parts.insert(.init(id: -1, base: "《" + ui("廣韻") + "》", pitch: "", tone: "", stacked: false), at: 0)
            }
            return parts
        }
        // 分韻撮要 has both IPA and a separate literal Jyutping spelling.
        let fields = raw.split(separator: "\t", maxSplits: 1)
        guard let ipa = fields.first else { return [] }
        var parts = ToneDisplay.rawParts(String(ipa), table: table, style: style, pitchStyle: pitch)
        if fields.count == 2 {
            parts.append(.init(id: parts.count, base: "  " + String(fields[1]), pitch: "", tone: "", stacked: false, italic: true))
        }
        return parts
    }
}

struct RimeReading: View {
    let raw: String
    let book: String
    var inButton = false
    @AppStorage(ReadingFormatPreferences.key) private var formats = ""
    @AppStorage("toneStyle") private var style = "baSheng"
    @AppStorage("pitchStyle") private var pitch = "curve"

    var body: some View {
        let parts = RimeReadings.parts(raw, book: book, preferences: .load(formats), style: style, pitch: pitch)
        if !parts.isEmpty {
            let label = parts.map { $0.base + $0.pitch + $0.tone }.joined()
            SystemText(label, parts: parts, smallerPitch: pitch == "number")
                .font(inButton ? .subheadline : .body)
                .allowsHitTesting(!inButton)
                .accessibilityIdentifier("rimeReading")
        }
    }
}
