import Foundation
import SQLite3

struct DictionaryFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct Reading: Identifiable, Codable, Hashable {
    let id: Int64
    let characters: String
    let language: String
    let pronunciation: String
    let note: String
}

struct ReadingContentKey: Hashable {
    let characters: String
    let language: String
    let pronunciation: String
    let note: String
    init(_ reading: Reading) {
        characters = reading.characters; language = reading.language
        pronunciation = reading.pronunciation; note = reading.note
    }
}

enum SearchMode: String, CaseIterable, Identifiable {
    case character = "漢字", pronunciation = "發音", note = "註釋"
    var id: String { rawValue }
    var column: String {
        switch self {
        case .character: return "字組"
        case .pronunciation: return "讀音"
        case .note: return "註釋"
        }
    }
}

// SQLite instr compares bytes. Keep literal matches and probe the NFC/NFD
// spellings of accented letters, without folding compatibility ideographs.
enum SearchSpellings {
    static func forms(_ text: String) -> [String] {
        guard !text.utf8.allSatisfy({ $0 < 128 }) else { return [text] }
        let composed = text.precomposedStringWithCanonicalMapping
        let decomposed = text.decomposedStringWithCanonicalMapping
        guard !text.utf8.elementsEqual(composed.utf8) || !text.utf8.elementsEqual(decomposed.utf8),
              !text.unicodeScalars.contains(where: {
                  (0xF900...0xFAFF).contains($0.value) || (0x2F800...0x2FA1F).contains($0.value)
              }) else { return [text] }
        var forms = [text]
        func add(_ form: String) {
            if !forms.contains(where: { $0.utf8.elementsEqual(form.utf8) }) { forms.append(form) }
        }
        add(composed)
        add(decomposed)
        // 西儒耳目資 combines a precomposed ç with a decomposed tone
        // mark in the same word. Bound SQL parameters for long pasted text.
        if composed.utf8.count <= 128 {
            var mixed = [""]
            for ch in composed {
                let letter = String(ch)
                let expanded = letter.decomposedStringWithCanonicalMapping
                if !letter.utf8.elementsEqual(expanded.utf8) {
                    guard mixed.count < 8 else { return forms }
                    mixed = mixed.map { $0 + letter } + mixed.map { $0 + expanded }
                } else {
                    for index in mixed.indices { mixed[index] += letter }
                }
            }
            mixed.forEach(add)
        }
        return forms
    }
}

// Match keyboard g and plain digits against IPA ɡ and raised digits.
// Preserve vowel distinctions, combining marks, tone values and source data.
struct PronunciationTerm {
    static let pairs = [("ɡ", "g"), ("⁰", "0"), ("¹", "1"), ("²", "2"), ("³", "3"),
                        ("⁴", "4"), ("⁵", "5"), ("⁶", "6"), ("⁷", "7"), ("⁸", "8"), ("⁹", "9")]
    let text: String
    private let spellings: [String]
    private let folds: [(String, String)]

    init(_ input: String) {
        var plain = input
        var pairs = [(String, String)]()
        for (ipa, keyboard) in Self.pairs {
            if plain.range(of: ipa, options: .literal) != nil {
                plain = plain.replacingOccurrences(of: ipa, with: keyboard, options: .literal)
            }
            if plain.range(of: keyboard, options: .literal) != nil { pairs.append((ipa, keyboard)) }
        }
        text = plain
        // A single occurrence only requires two literal probes. Mixed
        // spellings use at most one replacement per distinct symbol.
        if pairs.count == 1, let (ipa, keyboard) = pairs.first, let byte = keyboard.utf8.first,
           plain.utf8.firstIndex(of: byte) == plain.utf8.lastIndex(of: byte) {
            let alternate = plain.replacingOccurrences(of: keyboard, with: ipa, options: .literal)
            spellings = SearchSpellings.forms(plain) + SearchSpellings.forms(alternate)
            folds = []
        } else {
            spellings = SearchSpellings.forms(plain)
            folds = pairs
        }
    }

    func matches(_ value: String, prefix: Bool = false) -> Bool {
        func containsTerm(_ value: String, _ term: String) -> Bool {
            prefix ? value.utf8.starts(with: term.utf8) : value.utf8.firstRange(of: term.utf8) != nil
        }
        if containsTerm(value, text) { return true }
        if folds.isEmpty { return spellings.dropFirst().contains { containsTerm(value, $0) } }
        let comparable = folds.reduce(value) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .literal) }
        return spellings.contains { containsTerm(comparable, $0) }
    }

    // Only constants from pairs enter SQL. Query values remain bound.
    static func foldedColumn(_ column: String, using pairs: [(String, String)]) -> String {
        pairs.reduce(column) { "replace(\($0), '\($1.0)', '\($1.1)')" }
    }

    func predicate(column: String = "讀音", bindings: inout [String]) -> String {
        bindings += spellings
        let field = Self.foldedColumn(column, using: folds)
        return "(" + spellings.map { _ in "instr(\(field), ?) > 0" }.joined(separator: " OR ") + ")"
    }
}

// Instances never leave the repository actor. All user values use bound parameters.
final class SQLiteConnection {
    private var db: OpaquePointer?
    init(url: URL, readOnly: Bool = true) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(url.path, &db, flags | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "無法打開資料庫"
            if let db { sqlite3_close(db) }
            db = nil
            throw DictionaryFailure(message: message)
        }
        // Called only for 廣韻 rows. Never expose the preceding 18
        // romanizations and reconstructions as annotation text.
        let rc = sqlite3_create_function_v2(db, "guangyun_notes", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { context, _, args in
            guard let value = args?[0], let raw = sqlite3_value_text(value) else {
                sqlite3_result_null(context)
                return
            }
            // Scan delimiters in the SQLite buffer instead of decoding and
            // allocating a 24-element Swift array for every dictionary entry.
            let bytes = UnsafeBufferPointer(start: raw, count: Int(sqlite3_value_bytes(value)))
            var count = 0, start = 0
            for i in bytes.indices where bytes[i] == 0x2F {
                count += 1
                if count == 18 { start = i + 1 }
            }
            guard count == 23 else { sqlite3_result_null(context); return }
            sqlite3_result_text(context, raw.advanced(by: start), Int32(bytes.count - start),
                                unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }, nil, nil, nil)
        guard rc == SQLITE_OK else { throw DictionaryFailure(message: String(cString: sqlite3_errmsg(db))) }
    }
    deinit { sqlite3_close(db) }

    // Read backing rows directly for substring scans and primary-key lookups
    // after batched MATCH, only for the exact internal layout we generate.
    // Never write shadow tables. Imported / external / future layouts keep
    // using their public virtual table.
    func substringSource() throws -> String {
        guard let schema = try rows("SELECT sql FROM sqlite_master WHERE type='table' AND name='langs'").first?["sql"] else { return "langs" }
        let normalized = schema.lowercased().filter { !$0.isWhitespace }
        guard normalized.hasPrefix("createvirtualtablelangsusingfts5(字組,語言,讀音,註釋"),
              !normalized.contains("content="),
              try rows("PRAGMA table_info(langs)").compactMap({ $0["name"] }) == ["字組", "語言", "讀音", "註釋"],
              try rows("PRAGMA table_info(langs_content)").compactMap({ $0["name"] }) == ["id", "c0", "c1", "c2", "c3"]
        else { return "langs" }
        return "(SELECT id AS rowid, c0 AS 字組, c1 AS 語言, c2 AS 讀音, c3 AS 註釋 FROM langs_content)"
    }

    private func withStatement<T>(_ sql: String, _ values: [String], _ consume: (OpaquePointer) throws -> T) throws -> T {
        try Task.checkCancellation()
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DictionaryFailure(message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        for (index, value) in values.enumerated() {
            let result = value.withCString {
                sqlite3_bind_text(stmt, Int32(index + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            guard result == SQLITE_OK else { throw DictionaryFailure(message: "查詢參數綁定失敗") }
        }
        guard let stmt else { throw DictionaryFailure(message: "Empty SQL statement") }
        return try consume(stmt)
    }

    // Decode the five fixed columns directly, without a dictionary and a
    // decimal conversion of the row ID for every match.
    func readings(_ sql: String, _ values: [String], characters: Set<String>?, prefix: PronunciationTerm?,
                  offset: Int = 0, limit: Int = -1, formats: SelectedReadingFields? = nil) throws -> [Reading] {
        enableCancellation()
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        return try withStatement(sql, values) { stmt in
            func text(_ column: Int32) -> String {
                sqlite3_column_text(stmt, column).map { String(cString: $0) } ?? ""
            }
            var results = [Reading](), suffix = [Reading]()
            var skip = max(0, offset)
            let pageSize = limit < 0 ? Int.max : max(1, limit)
            let end = pageSize > Int.max - skip ? Int.max : skip + pageSize
            while results.count < (prefix == nil ? pageSize : end) {
                let code = sqlite3_step(stmt)
                try Task.checkCancellation()
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW else { throw DictionaryFailure(message: String(cString: sqlite3_errmsg(db))) }
                var group = text(1)
                if let characters {
                    if !characters.contains(group) {
                        group = group.split(whereSeparator: { $0.isWhitespace }).filter { characters.contains(String($0)) }.joined(separator: " ")
                    }
                    // FTS folds case and can discard diacritics. Only exact
                    // matches count towards a page or language coverage.
                    guard !group.isEmpty else { continue }
                    if skip > 0 { skip -= 1; continue }
                }
                let row = Reading(id: sqlite3_column_int64(stmt, 0), characters: group,
                                  language: text(2), pronunciation: text(3), note: text(4))
                guard let prefix else { results.append(row); continue }
                let startsWithTerm: Bool
                if let fields = formats?.values(row.pronunciation, language: row.language) {
                    startsWithTerm = fields.contains { prefix.matches($0, prefix: true) }
                    guard startsWithTerm || fields.contains(where: { prefix.matches($0) }) else { continue }
                } else {
                    startsWithTerm = prefix.matches(row.pronunciation, prefix: true)
                }
                if startsWithTerm { results.append(row) }
                else if suffix.count < end { suffix.append(row) }
            }
            results.append(contentsOf: suffix.prefix(end - results.count))
            if prefix != nil && skip > 0 { results.removeFirst(min(skip, results.count)) }
            return results
        }
    }

    func rows(_ sql: String, _ values: [String] = []) throws -> [[String: String]] {
        var result = [[String: String]]()
        try forEachRow(sql, values) { result.append($0) }
        return result
    }

    func forEachRow(_ sql: String, _ values: [String], _ consume: ([String: String]) throws -> Void) throws {
        try withStatement(sql, values) { stmt in
            let columns = (0..<sqlite3_column_count(stmt)).map { String(cString: sqlite3_column_name(stmt, $0)) }
            while true {
                try Task.checkCancellation()
                let code = sqlite3_step(stmt)
                if code == SQLITE_DONE { return }
                guard code == SQLITE_ROW else { try Task.checkCancellation(); throw DictionaryFailure(message: String(cString: sqlite3_errmsg(db))) }
                var row = [String: String]()
                for (index, key) in columns.enumerated() {
                    row[key] = sqlite3_column_text(stmt, Int32(index)).map { String(cString: $0) } ?? ""
                }
                try consume(row)
            }
        }
    }

    // Token positions remain indexed; only unused per-document length statistics
    // are omitted. No ranking functions are used by dictionary or map queries.
    static func storageSchema(_ sql: String, table: String) -> String {
        guard table == "langs", sql.range(of: "using\\s+fts5", options: [.regularExpression, .caseInsensitive]) != nil else { return sql }
        if sql.range(of: "columnsize\\s*=", options: [.regularExpression, .caseInsensitive]) != nil {
            return sql.replacingOccurrences(of: "columnsize\\s*=\\s*1", with: "columnsize=0", options: [.regularExpression, .caseInsensitive])
        }
        guard let end = sql.lastIndex(of: ")") else { return sql }
        var result = sql; result.insert(contentsOf: ", columnsize=0", at: end); return result
    }
    func needsStorageOptimization() throws -> Bool {
        try canRebuildStorage(legacyOnly: true)
    }
    func canRebuildStorage(legacyOnly: Bool = false) throws -> Bool {
        let names = Set(try rows("SELECT name FROM sqlite_master WHERE type='table'").compactMap { $0["name"] })
        // Do not rebuild an unrecognized custom database and lose extra tables.
        let expected = Set(["langs", "info", "mcpdict"].flatMap { name in
            [name] + ["data", "idx", "content", "docsize", "config"].map { name + "_" + $0 }
        })
        return (!legacyOnly || names.contains("langs_docsize")) && names.contains("langs_content")
            && names.subtracting(expected).allSatisfy { $0.hasPrefix("sqlite_") }
    }
    func enableCancellation() {
        sqlite3_progress_handler(db, 10_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
    }
    func compactStoragePages() throws {
        _ = try rows("INSERT INTO langs(langs) VALUES('optimize')")
        _ = try rows("VACUUM")
    }

    // Reuse one compiled INSERT for every row in a TSV instead of preparing it
    // once per pronunciation. The connection remains owned by its importing task.
    func batch(_ sql: String, _ body: (_ execute: ([String]) throws -> Void) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DictionaryFailure(message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        try body { values in
            try Task.checkCancellation()
            sqlite3_reset(statement); sqlite3_clear_bindings(statement)
            guard values.count == Int(sqlite3_bind_parameter_count(statement)) else {
                throw DictionaryFailure(message: "寫入參數數量不符")
            }
            for (index, value) in values.enumerated() {
                let code = value.withCString { sqlite3_bind_text(statement, Int32(index + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
                guard code == SQLITE_OK else { throw DictionaryFailure(message: "寫入參數綁定失敗") }
            }
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw DictionaryFailure(message: String(cString: sqlite3_errmsg(db)))
            }
        }
    }
    func transaction(_ body: () throws -> Void) throws {
        _ = try rows("BEGIN IMMEDIATE")
        do { try body(); _ = try rows("COMMIT") }
        catch {
            // Cleanup must run even when the importing task was cancelled.
            // rows() checks cancellation before stepping and would skip rollback.
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }
    // A legacy FTS schema may leave 語言 UNINDEXED. MATCH would
    // silently skip those rows on both archive creation and removal.
    private func languageFilters(_ names: [String], schema: String,
                                 apply: (String, [String]) throws -> Void) throws {
        guard !names.isEmpty else { return }
        let definition = try rows("SELECT sql FROM \(schema).sqlite_master WHERE name='langs'").first?["sql"] ?? ""
        let exact = "語言 IN (SELECT value FROM json_each(?))"
        if definition.uppercased().contains("UNINDEXED") || names.contains(where: { $0.rangeOfCharacter(from: .alphanumerics) == nil }) {
            // One exact scan also covers names the tokenizer cannot represent.
            try apply(exact, [String(decoding: JSONEncoder().encode(names), as: UTF8.self)])
            return
        }
        for start in stride(from: 0, to: names.count, by: 128) {
            try Task.checkCancellation()
            let batch = Array(names[start...].prefix(128))
            let expression = "語言 : (" + batch.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: " OR ") + ")"
            let json = String(decoding: try JSONEncoder().encode(batch), as: UTF8.self)
            try apply("langs MATCH ? AND " + exact, [expression, json])
        }
    }
    func removeLanguages(_ names: [String]) throws {
        guard !names.isEmpty else { return }
        try languageFilters(names, schema: "main") { condition, bindings in
            _ = try rows("DELETE FROM langs WHERE rowid IN (SELECT rowid FROM langs WHERE \(condition))", bindings)
        }
        let json = String(decoding: try JSONEncoder().encode(names), as: UTF8.self)
        _ = try rows("DELETE FROM info WHERE 簡稱 IN (SELECT value FROM json_each(?))", [json])
    }

    // BEGIN IMMEDIATE also reserves writable attached databases. Source tables
    // are immutable inputs: opening them read-only lets downloads and background
    // compaction read the same source without competing for its write lock.
    func attachReadOnly(_ url: URL, as schema: String) throws {
        guard schema.range(of: "^[A-Za-z][A-Za-z0-9_]*$", options: .regularExpression) != nil,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            throw DictionaryFailure(message: "無法打開資料庫")
        }
        components.queryItems = [URLQueryItem(name: "mode", value: "ro")]
        guard let uri = components.url?.absoluteString else {
            throw DictionaryFailure(message: "無法打開資料庫")
        }
        _ = try rows("ATTACH DATABASE ? AS \(schema)", [uri])
    }

    // When most tables are removed, copy the small retained set into a fresh
    // staging database instead of journaling and deleting millions of old rows.
    // Preserve row IDs, extra metadata columns and independent reference data.
    func copyRetainedLanguages(from source: URL, names: [String]? = nil) throws {
        try attachReadOnly(source, as: "retained")
        defer { _ = try? rows("DETACH DATABASE retained") }
        func quoted(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        try transaction {
            var columns = [String: String]()
            for name in ["langs", "info", "mcpdict"] {
                guard let sql = try rows("SELECT sql FROM retained.sqlite_master WHERE name=?", [name]).first?["sql"] else {
                    throw DictionaryFailure(message: "字表結構缺失")
                }
                _ = try rows(Self.storageSchema(sql, table: name))
                let fields = try rows("PRAGMA retained.table_info(\(name))").compactMap { $0["name"] }
                columns[name] = (["rowid"] + fields).map(quoted).joined(separator: ",")
            }
            let languageColumns = columns["langs"]!
            if let names {
                try languageFilters(names, schema: "retained") { condition, bindings in
                    _ = try rows("INSERT INTO main.langs (\(languageColumns)) SELECT \(languageColumns) FROM retained.langs WHERE \(condition)", bindings)
                }
                let json = String(data: try JSONEncoder().encode(names), encoding: .utf8)!
                let infoColumns = columns["info"]!
                _ = try rows("INSERT INTO main.info (\(infoColumns)) SELECT \(infoColumns) FROM retained.info WHERE 簡稱 IN (SELECT value FROM json_each(?))", [json])
            } else {
                _ = try rows("INSERT INTO main.langs (\(languageColumns)) SELECT \(languageColumns) FROM retained.langs ORDER BY rowid")
                let infoColumns = columns["info"]!
                _ = try rows("INSERT INTO main.info (\(infoColumns)) SELECT \(infoColumns) FROM retained.info ORDER BY rowid")
            }
            let referenceColumns = columns["mcpdict"]!
            _ = try rows("INSERT INTO main.mcpdict (\(referenceColumns)) SELECT \(referenceColumns) FROM retained.mcpdict")
        }
    }

    func validate(requireSample: Bool = true, checkIntegrity: Bool = true) throws {
        if checkIntegrity {
            guard try rows("PRAGMA quick_check").first?.values.first == "ok" else {
                throw DictionaryFailure(message: "資料庫完整性檢查失敗")
            }
        }
        for (table, fields) in ["langs": ["字組", "語言", "讀音", "註釋"], "info": ["簡稱", "語言"], "mcpdict": ["漢字"]] {
            let actual = Set(try rows("PRAGMA table_info(\(table))").compactMap { $0["name"] })
            guard Set(fields).isSubset(of: actual) else { throw DictionaryFailure(message: "不相容的資料表：\(table)") }
        }
        let sample = try rows("SELECT rowid FROM langs WHERE langs MATCH ? LIMIT 1", ["字組 : \"中\""])
        guard !requireSample || !sample.isEmpty else {
            throw DictionaryFailure(message: "FTS5 查字測試未通過")
        }
    }
}

actor DictionaryRepository {
    private var connection: SQLiteConnection?
    private var statisticsCache = [String: [String: String]]()

    private var activeURL: URL?
    func open(_ url: URL) throws {
        guard activeURL != url else { return }
        connection = try SQLiteConnection(url: url); activeURL = url; statisticsCache = [:]
    }

    // Validate before touching the active connection; failed activation preserves it.
    func activate(_ url: URL, requireSample: Bool = true, checkIntegrity: Bool = true, commitPointer: () throws -> Void) async throws {
        try await Task.detached(priority: .utility) {
            let candidate = try SQLiteConnection(url: url)
            try candidate.validate(requireSample: requireSample, checkIntegrity: checkIntegrity)
        }.value
        try Task.checkCancellation()
        let candidate = try SQLiteConnection(url: url)
        try commitPointer()
        connection = candidate; activeURL = url
        statisticsCache = [:]
    }

    func clear(commitPointer: () throws -> Void) throws {
        try commitPointer()
        connection = nil; activeURL = nil
        statisticsCache = [:]
    }

    func languages() throws -> [String] {
        guard let connection else { return [] }
        return try connection.rows("SELECT DISTINCT 簡稱 FROM info WHERE 簡稱 != '' ORDER BY 簡稱").compactMap { $0["簡稱"] }
    }

    // Use the existing FTS language index to narrow small selections before substring
    // matching. Keep the exact SQL filter too: FTS normalization is not identity.
    private func languageCandidates(_ names: [String]) -> String? {
        // Long FTS OR chains revisit each term for each hit. For large
        // selections a single pass over the content table is cheaper.
        guard !names.isEmpty, names.count <= 64,
              names.allSatisfy({ $0.rangeOfCharacter(from: .alphanumerics) != nil }) else { return nil }
        let quoted = names.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return "語言 : (" + quoted.joined(separator: " OR ") + ")"
    }

    func search(_ input: String, mode: SearchMode, language: String, offset: Int = 0, languages: [String]? = nil, limit: Int = 100) throws -> [Reading] {
        guard let connection else { throw DictionaryFailure(message: "請先在「字表」頁下載詞典") }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.utf8.contains(0), languages?.isEmpty != true else { return [] }
        // FTS indexes some canonically equivalent ideographs separately.
        let terms = mode == .character ? CharacterResults.characters(text, key: { Data($0.utf8) }) : [text]
        guard !terms.isEmpty else { return [] }
        // Direct MATCH can stop as soon as a short page fills.
        let batched = terms.count > (limit < 0 ? 64 : 512)
        let scope = languages ?? (language.isEmpty ? [] : [language])
        // Only use the language index when the schema confirms it is indexed.
        // Imported databases may declare 語言 UNINDEXED.
        // unicode61 does not index symbols such as □. Keep the exact
        // character filter below, including when symbols and Han are mixed.
        let literalGroup = mode == .character && terms.contains {
            $0.rangeOfCharacter(from: .alphanumerics) == nil
        }
        let scan = batched || literalGroup || mode != .character ? try connection.substringSource() : "langs"
        let candidates = (literalGroup || mode != .character) && scan != "langs" ? languageCandidates(scope) : nil
        let source = candidates == nil ? scan : "langs"
        let pronunciation = mode == .pronunciation ? PronunciationTerm(text) : nil
        let select = "SELECT rowid AS id, 字組, 語言, 讀音, 註釋 FROM " + source + " WHERE "
        func quote(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        func expression(_ terms: ArraySlice<String>) -> String {
            "\(mode.column) : (" + terms.map(quote).joined(separator: " OR ") + ")"
        }
        var sql = select + "langs MATCH ?"
        var bindings: [String]
        if literalGroup {
            // Bound SQL work for long pasted input. readings() intersects
            // each returned group with the term set before applying pagination.
            if terms.count <= 8 {
                sql = select + "(" + terms.map { _ in "instr(字組, ?) > 0" }.joined(separator: " OR ") + ")"
                bindings = terms
            } else {
                // Most rows are a single scalar. Let SQLite discard those
                // misses using one lookup set, and verify groups in Swift.
                sql = select + "(length(字組) > 1 OR 字組 IN (SELECT value FROM json_each(?)))"
                bindings = [String(decoding: try JSONEncoder().encode(terms), as: UTF8.self)]
            }
        } else if batched {
            // A long FTS5 OR chain checks every term for each hit. Bound
            // that work and merge row IDs before decoding multi-character rows.
            // For long text in one language, intersect its index before
            // building the ID set. Imported schemas may not index 語言.
            let point = source != "langs" && scope.count == 1 ? languageCandidates(scope) : nil
            let restriction = point.map { " AND " + $0 } ?? ""
            let batchSize = 16
            let batches = stride(from: 0, to: terms.count, by: batchSize).map {
                expression(terms[$0...].prefix(batchSize)) + restriction
            }
            sql = select + "rowid IN (SELECT langs.rowid FROM json_each(?) q CROSS JOIN langs WHERE langs MATCH q.value)"
            bindings = [String(decoding: try JSONEncoder().encode(batches), as: UTF8.self)]
        } else if let pronunciation {
            bindings = []
            var predicates = [pronunciation.predicate(bindings: &bindings)]
            for candidate in ReadingFormatEngine.shared.searchAlternatives(for: pronunciation.text) {
                let placeholders = candidate.languages.map { _ in "?" }.joined(separator: ",")
                bindings += candidate.languages
                let match = PronunciationTerm(candidate.text).predicate(bindings: &bindings)
                predicates.append("(語言 IN (" + placeholders + ") AND " + match + ")")
            }
            sql = select + "(" + predicates.joined(separator: " OR ") + ")"
        } else if mode == .note {
            // Some historical tables keep editorial annotations at the end
            // of the reading. Never scan the IPA itself as if it were a note.
            let inline = """
                CASE WHEN instr(讀音, '〚') > 0 AND substr(讀音, -1) = '〛'
                     THEN substr(讀音, instr(讀音, '〚'))
                     WHEN 語言 = '廣韻' THEN guangyun_notes(讀音)
                     WHEN 語言 = '白－沙上古' AND instr(讀音, ' (') > 0
                     THEN substr(讀音, instr(讀音, ' (') + 1)
                     ELSE '' END
                """
            let fragments = text.split(whereSeparator: { $0.isWhitespace }).map { SearchSpellings.forms(String($0)) }
            if fragments.count <= 64 {
                bindings = []
                let conditions = fragments.map { forms in
                    let probes = forms.map { form in
                        bindings.append(form)
                        let parameter = "?\(bindings.count)"
                        return "instr(註釋, \(parameter)) > 0 OR instr(\(inline), \(parameter)) > 0"
                    }
                    return "(" + probes.joined(separator: " OR ") + ")"
                }
                sql = select + conditions.joined(separator: " AND ")
            } else {
                sql = select + """
                    NOT EXISTS (SELECT 1 FROM json_each(?) part WHERE NOT EXISTS (
                        SELECT 1 FROM json_each(part.value) term
                        WHERE instr(註釋, term.value) > 0 OR instr(\(inline), term.value) > 0))
                    """
                bindings = [String(decoding: try JSONEncoder().encode(fragments), as: UTF8.self)]
            }
        } else {
            bindings = [expression(terms[...])]
        }
        if let candidates {
            sql += " AND langs MATCH ?"
            bindings.append(candidates)
        }
        if let languages {
            sql += " AND 語言 IN (SELECT value FROM json_each(?))"
            bindings.append(String(data: try JSONEncoder().encode(languages), encoding: .utf8)!)
        } else if !language.isEmpty { sql += " AND 語言 = ?"; bindings.append(language) }
        if mode == .character {
            return try connection.readings(sql + " ORDER BY rowid", bindings, characters: Set(terms),
                                           prefix: nil, offset: offset, limit: limit)
        }
        if let pronunciation {
            // Filter composite readings before counting, prefix ordering and
            // pagination. A hidden field must not consume a result slot.
            return try connection.readings(sql + " ORDER BY rowid", bindings, characters: nil,
                prefix: pronunciation, offset: offset, limit: limit, formats: SelectedReadingFields())
        }
        bindings.append(String(limit < 0 ? -1 : max(1, limit)))
        bindings.append(String(max(0, offset)))
        return try connection.readings(sql + " ORDER BY rowid LIMIT ? OFFSET ?", bindings, characters: nil, prefix: nil)
    }
    func searchAllCharacters(_ input: String, language: String, languages: [String]? = nil) throws -> [Reading] {
        try search(input, mode: .character, language: language, languages: languages, limit: -1)
    }

    func toolLanguageRows(_ language: String) throws -> [Reading] {
        guard let connection else { throw DictionaryFailure(message: "請先在「字表」頁下載詞典") }
        let candidates = try connection.substringSource() == "langs" ? nil : languageCandidates([language])
        let sql = "SELECT rowid, 字組, 語言, 讀音, 註釋 FROM langs WHERE 語言 = ?" +
            (candidates == nil ? "" : " AND langs MATCH ?") + " ORDER BY rowid"
        return try connection.readings(sql, [language] + (candidates.map { [$0] } ?? []),
                                       characters: nil, prefix: nil)
    }

    func tableStatistics(_ language: String) throws -> [String: String] {
        guard let connection else { return [:] }
        if let cached = statisticsCache[language] { return cached }
        let candidates = try connection.substringSource() == "langs" ? nil : languageCandidates([language])
        let sql = "SELECT 字組, 讀音, 註釋 FROM langs WHERE 語言 = ?" + (candidates == nil ? "" : " AND langs MATCH ?")
        let rows = try connection.rows(sql, [language] + (candidates.map { [$0] } ?? []))
        guard !rows.isEmpty else { return [:] }
        var chars = Set<String>(), syllables = Set<String>(), toneless = Set<String>(), boxes = Set<String>()
        for row in rows {
            let pronunciation = row["讀音"] ?? ""
            for ch in (row["字組"] ?? "").split(whereSeparator: { $0.isWhitespace }) {
                if ch == "□" { boxes.insert(pronunciation + "\t" + (row["註釋"] ?? "")) }
                else { chars.insert(String(ch)) }
            }
            syllables.insert(pronunciation)
            toneless.insert(String(pronunciation.prefix { !$0.isNumber }))
        }
        let result = ["字數": String(chars.count + boxes.count), "□數": String(boxes.count), "音節數": String(syllables.count), "不帶調音節數": String(toneless.count)]
        statisticsCache[language] = result
        return result
    }

    func searchAll(_ input: String, mode: SearchMode, language: String, languages: [String]?) throws -> [Reading] {
        try search(input, mode: mode, language: language, languages: languages, limit: -1)
    }

}
