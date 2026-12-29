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

extension RimeReadings {
    struct Line: Identifiable {
        let parts: [ToneDisplay.Part]
        let request: IPARequest?
        var id: Int { parts.first?.id ?? 0 }
    }

    // DrienghTriang stores the primary reconstruction in the caption and
    // only its second reading in "readings". Other captions are not IPA.
    static func captionRequest(_ caption: String, book: String) -> IPARequest? {
        guard book == "鄭張尚芳", !caption.isEmpty else { return nil }
        var request = IPARequest(caption)
        request.table = "鄭張上古"
        return request
    }

    static func lines(_ raw: String, book: String, preferences: ReadingFormatPreferences,
                      style: String, pitch: String, playback: Bool) -> [Line] {
        let formatted = parts(raw, book: book, preferences: preferences, style: style, pitch: pitch)
        guard !formatted.isEmpty else { return [] }
        guard playback else { return [Line(parts: formatted, request: nil)] }
        if let request = captionRequest(raw, book: book) {
            return [Line(parts: formatted, request: request)]
        }
        guard let table = table(for: book) else { return [Line(parts: formatted, request: nil)] }
        if let key = ReadingFormatEngine.key(for: table.name) {
            return lines(raw, table: table, formatted: formatted, key: key)
        }
        // The second field of 分韻撮要 is a written transliteration of the
        // same syllable. Pass only the source IPA and the archive tone keys.
        let sound = String(raw.prefix { $0 != "\t" })
        return [Line(parts: formatted, request: sound.isEmpty ? nil : IPARequest(sound, table: table))]
    }

    static func lines(_ raw: String, table: TablePackage, formatted: [ToneDisplay.Part], key: String) -> [Line] {
        // Keep each reconstruction with its attribution, tone and original
        // composite record. The upstream reader interprets the source fields.
        var output = [Line]()
        var start = 0
        var form: String?
        for (i, part) in formatted.enumerated() {
            if let spoken = part.spokenForm, !spoken.isEmpty { form = spoken }
            if part.base == " ", let spoken = form {
                output.append(Line(parts: Array(formatted[start..<i]),
                                   request: IPARequest(raw, table: table, preferred: spoken)))
                start = i + 1
                form = nil
            }
        }
        // With only romanization selected, asking the reader for a whole
        // Guangyun record would play all fourteen reconstructions in turn.
        if key == "mc_display", output.isEmpty, form == nil, formatted.contains(where: { $0.italic }) {
            form = ReadingFormatEngine.shared.parts(raw, table: table, style: "hidden", pitch: "hidden",
                                                     preferences: ReadingFormatPreferences())?
                .first(where: { $0.spokenForm?.isEmpty == false })?.spokenForm
        }
        if start < formatted.count {
            let request = form.map { IPARequest(raw, table: table, preferred: $0) }
            output.append(Line(parts: Array(formatted[start...]), request: request))
        }
        return output
    }
}

struct RimeReading: View {
    let raw: String
    let book: String
    var inButton = false
    @Environment(\.ipaPlaybackEnabled) private var playback
    @AppStorage(ReadingFormatPreferences.key) private var formats = ""
    @AppStorage("toneStyle") private var style = "baSheng"
    @AppStorage("pitchStyle") private var pitch = "curve"

    var body: some View {
        let lines = RimeReadings.lines(raw, book: book, preferences: .load(formats), style: style,
                                       pitch: pitch, playback: playback)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(lines) { line in
                    let label = line.parts.map { $0.base + $0.pitch + $0.tone }.joined()
                    HStack(spacing: 3) {
                        SystemText(label, parts: line.parts, smallerPitch: pitch == "number")
                            .font(inButton ? .subheadline : .body)
                            .allowsHitTesting(!inButton)
                            .accessibilityIdentifier("rimeReading")
                        if let request = line.request {
                            IPAPlayButton(request: request, compact: inButton).fixedSize().layoutPriority(1)
                        }
                    }
                }
            }
        }
    }
}

// Keep the full-row navigation target behind the visible content. Playback
// buttons have their own hit regions and never trigger navigation.
extension View {
    func rimeEntry(label: String, identifier: String, action: @escaping () -> Void) -> some View {
        background {
            Button(action: action) {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
            .accessibilityHidden(false)
        }
    }
}
