import Foundation

// A dictionary record can carry several readings of the same headword. Keep
// the source ID, note and markers on each form, without rewriting the table.
enum DictionaryPronunciations {
    private static func isSeparator(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "\t", "/", "／", "∕", "⁄", "、", ",", "，", ";", "；", "|": return true
        default: return false
        }
    }

    // The annotation belongs to the headword, not to the syllable.
    // Keep it in the reading for display, copying and saved items.
    static func homophoneKey(_ raw: String, language: String) -> String {
        var key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.hasSuffix("〛"), let annotation = key.firstIndex(of: "〚") {
            key = String(key[..<annotation])
        } else if language == "白－沙上古", let annotation = key.range(of: " (") {
            key = String(key[..<annotation.lowerBound])
        } else if language == "廣韻" {
            let fields = key.split(separator: "/", omittingEmptySubsequences: false)
            if fields.count == 24 { key = fields.prefix(18).joined(separator: "/") }
        }
        if key.count > 4 && key.hasPrefix("**") && key.hasSuffix("**") {
            key = String(key.dropFirst(2).dropLast(2))
        }
        return key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func alternatives(of row: Reading, preserveSpellings: Bool = false) -> [Reading]? {
        let text = row.pronunciation
        guard text.unicodeScalars.contains(where: isSeparator) else { return nil }
        // In these tables slashes delimit fields for the format engine,
        // e.g. multiple reconstructions of a single Middle Chinese reading.
        let fields: Bool
        switch ReadingFormatEngine.key(for: row.language) {
        case "mc_display", "zt_display", "zyyy_display", "dgy_display": fields = true
        default: fields = false
        }
        if fields && !text.contains("\t") { return nil }

        var forms = [String]()
        var closing = [Unicode.Scalar]()
        let scalars = text.unicodeScalars
        var start = scalars.startIndex
        func append(until end: String.Index) {
            let form = String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !form.isEmpty { forms.append(form) }
        }
        for index in scalars.indices {
            let ch = scalars[index]
            if ch == "\t" || (!fields && closing.isEmpty && isSeparator(ch)) {
                append(until: index)
                start = scalars.index(after: index)
                closing.removeAll(keepingCapacity: true)
            } else if ch == closing.last {
                closing.removeLast()
            } else {
                switch ch {
                case "(": closing.append(")")
                case "（": closing.append("）")
                case "{": closing.append("}")
                case "〚": closing.append("〛")
                case "[": closing.append("]")
                case "［": closing.append("］")
                default: break
                }
            }
        }
        guard start != scalars.startIndex else { return nil }
        append(until: scalars.endIndex)
        guard forms.count > 1 else { return nil }
        // 鄭張上古 records append a single shared position after A/B.
        if row.language == "鄭張上古", let last = forms.last, last.hasSuffix("〛"),
           let position = last.firstIndex(of: "〚"), !forms.dropLast().contains(where: { $0.contains("〚") }) {
            let annotation = String(last[position...])
            for i in 0..<(forms.count - 1) { forms[i] += annotation }
        }
        var seen = Set<String>()
        return forms.compactMap { form in
            guard preserveSpellings || seen.insert(form).inserted else { return nil }
            return Reading(id: row.id, characters: row.characters, language: row.language,
                           pronunciation: form, note: row.note)
        }
    }

    static func expanded(_ rows: [Reading], pronunciationQuery: String? = nil) -> [Reading] {
        // Most searches have no multi-reading rows. Share their original buffer.
        var output = [Reading](), promoted = [Reading](), deferred = [Reading]()
        var next = 0
        let query = pronunciationQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let term = PronunciationTerm(query)
        lazy var aliases = ReadingFormatEngine.shared.searchAlternatives(for: term.text).map {
            (languages: $0.languages, term: PronunciationTerm($0.text))
        }
        for (i, row) in rows.enumerated() {
            if i.isMultiple(of: 512), Task.isCancelled { return [] }
            guard let forms = alternatives(of: row, preserveSpellings: !query.isEmpty) else { continue }
            if next == 0 { output.reserveCapacity(rows.count) }
            output.append(contentsOf: rows[next..<i])
            next = i + 1
            if query.isEmpty {
                output.append(contentsOf: forms)
            } else {
                // SQL matched the combined source field. Keep only the forms
                // that match, unless the query itself spans the separator.
                // Match SQLite instr exactly, including a base vowel before a
                // combining mark or a mark searched on its own. String.contains
                // compares graphemes and can discard a hit or admit unrelated forms.
                let matched = forms.filter { form in
                    term.matches(form.pronunciation) || aliases.contains {
                        $0.languages.contains(row.language) && $0.term.matches(form.pronunciation)
                    }
                }
                let sourceIsPrefix = term.matches(row.pronunciation, prefix: true)
                // Prefer a literal spelling when the same syllable occurs
                // twice in NFC/NFD. Keep other distinct forms in source order.
                var unique = [Reading](), positions = [String: Int]()
                for form in matched.isEmpty ? forms : matched {
                    if let position = positions[form.pronunciation] {
                        if form.pronunciation.utf8.firstRange(of: query.utf8) != nil {
                            unique[position] = form
                        }
                    } else {
                        positions[form.pronunciation] = unique.count
                        unique.append(form)
                    }
                }
                for form in unique {
                    let isPrefix = term.matches(form.pronunciation, prefix: true)
                    if isPrefix == sourceIsPrefix { output.append(form) }
                    else if isPrefix { promoted.append(form) }
                    else { deferred.append(form) }
                }
            }
        }
        guard next > 0 else { return rows }
        output.append(contentsOf: rows[next...])
        // Full pronunciation queries are already partitioned prefix-first by
        // SQLiteConnection. Only a newly separated form can change partitions.
        if !promoted.isEmpty || !deferred.isEmpty {
            let boundary = output.firstIndex { !term.matches($0.pronunciation, prefix: true) } ?? output.endIndex
            output.insert(contentsOf: promoted + deferred, at: boundary)
        }
        return output
    }
}
