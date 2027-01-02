import Foundation

enum WordSource: String, Codable, CaseIterable {
    case mcp = "MCPDict", atlas = "方音圖鑑"

    // Temporarily hide Atlas without changing existing archive IDs or stored rows.
    static let enabled: [WordSource] = [.mcp]
}

struct WordTable: Codable, Identifiable, Hashable {
    let source: WordSource
    let name: String
    let location: TableLocation?
    let area: String
    var file: String?
    var count: Int?
    var id: String { source.rawValue + "/" + name }
    var metadata: [String: String]?
    var gitBlob: String?

    func needsDownload(over local: WordTable?) -> Bool {
        guard let local else { return true }
        if source == .atlas { return count != local.count }
        // The download URL contains the *repository* revision. Prefer the
        // individual TSV identity; older installations have only manuscript IDs.
        if let gitBlob, let saved = local.gitBlob { return gitBlob != saved }
        if let hash = metadata?["原稿SHA256"], hash.count == 64, let saved = local.metadata?["原稿SHA256"] {
            return hash != saved
        }
        return file != local.file
    }
}

struct WordEntry: Identifiable {
    let id: Int64
    let tableID: String
    let head: String
    let ipa: String
    let note: String
    let spelling: String
}

struct WordQuery: Equatable {
    var text = ""
    var tables: Set<String>?
    var pointNames = [String: String]()
    var byLanguage = false
    var exact: String?
    var sourceOrder = false
}

struct WordMatches {
    var entries = [WordEntry]()
    var counts = [String: Int]()
    var mapNotes = [String: String]()
    var total: Int { counts.values.reduce(0, +) }
}

enum WordFeed {
    static let atlas = URL(string: "https://dialects.yzup.top/api/vocabulary/search/")!
    private struct AtlasCatalog: Decodable {
        struct Point: Decodable {
            let location_name: String
            let longitude, latitude: Double
            let entry_count: Int
            let vocabulary_source, description: String?
            let province, city, county, town, administrative_village, natural_village, atlas_region, yindian_region: String?
        }
        let points: [Point]
    }
    static var invalid: DictionaryFailure { DictionaryFailure(message: ui("詞表資料不完整，請更新目錄後重試。")) }

    // Retry only idempotent reads. Keep completed pages of a long download in memory.
    private static func get(_ url: URL) async throws -> Data {
        for attempt in 0...2 {
            do { return try await UpstreamTables.get(url) }
            catch {
                try Task.checkCancellation()
                if attempt == 2 || error is UpstreamRateLimit { throw error }
                try await Task.sleep(for: .seconds(attempt + 1))
            }
        }
        throw invalid
    }

    static func catalog(_ source: WordSource, waiting: @escaping AtlasClient.Waiting = { _ in }) async throws -> [WordTable] {
        if source == .atlas {
            let data = try await AtlasClient.shared.get(atlas.appendingPathComponent("map-points"), waiting: waiting)
            let response = try JSONDecoder().decode(AtlasCatalog.self, from: data)
            return response.points.map { point in
                let area = [point.province, point.city, point.county, point.atlas_region, point.yindian_region]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                return WordTable(source: source, name: point.location_name,
                                 location: TableLocation(longitude: point.longitude, latitude: point.latitude),
                                 area: area, count: point.entry_count, metadata: [
                                    "省": point.province ?? "", "市": point.city ?? "", "縣": point.county ?? "",
                                    "鎮": point.town ?? "", "村": point.administrative_village ?? "", "自然村": point.natural_village ?? "",
                                    "地圖集二分區": point.atlas_region ?? "", "音典分區": point.yindian_region ?? "",
                                    "詞表來源": point.vocabulary_source ?? "", "詞表說明": point.description ?? ""
                                 ])
            }
        }
        struct Commit: Decodable { let sha: String }
        let api = URL(string: "https://api.github.com/repos/osfans/MCPDict/commits/master")!
        let commit = try JSONDecoder().decode(Commit.self, from: await get(api))
        guard commit.sha.count == 40, commit.sha.allSatisfy(\.isHexDigit) else { throw invalid }
        let base = URL(string: "https://raw.githubusercontent.com/osfans/MCPDict/\(commit.sha)/wordtools/tables/")!
        let data = try await get(base.appendingPathComponent("_詞表檔案.json"))
        guard let catalog = try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { throw invalid }
        struct File: Decodable { let name: String; let sha: String }
        let listing = URL(string: "https://api.github.com/repos/osfans/MCPDict/contents/wordtools/tables/data?ref=\(commit.sha)")!
        // If GitHub's directory API is unavailable the original registry can
        // still be used to download and inspect word lists.
        let files = try? JSONDecoder().decode([File].self, from: await UpstreamTables.get(listing))
        try Task.checkCancellation()
        let hashes = Dictionary((files ?? []).map { ($0.name, $0.sha) }, uniquingKeysWith: { first, _ in first })
        return try catalog.map { name, fields in
            guard let file = fields["文件名"] as? String, file.hasSuffix(".tsv"), !file.contains("/") else { throw invalid }
            let area = ["地點", "地圖集二分區", "音典分區"].compactMap { fields[$0] as? String }.joined(separator: " · ")
            return WordTable(source: source, name: name, location: TableLocation.parse(fields["經緯度"] as? String ?? ""),
                             area: area, file: base.appendingPathComponent("data").appendingPathComponent(file).absoluteString,
                             metadata: UpstreamTables.metadataStrings(fields), gitBlob: hashes[file])
        }
    }

    static func fetch(_ table: WordTable, waiting: @escaping AtlasClient.Waiting = { _ in }, progress: @Sendable (Double) async -> Void) async throws -> [[String]] {
        if table.source == .mcp {
            guard let file = table.file, let url = URL(string: file) else { throw invalid }
            return try parseTSV(await get(url))
        }
        return try await AtlasDownload.fetch(table, waiting: waiting, progress: progress)
    }

    // wordtools v3 separates the definition from the supplementary remark.
    // Keep the on-device schema, including the spelling column in older files.
    private static func columns(_ fields: [String]) throws -> Int {
        guard (3...5).contains(fields.count),
              ["汉字", "漢字", "詞語", "词语"].contains(fields[0]),
              ["音标", "音標", "讀音", "读音"].contains(fields[1]) || (fields.count == 3 && fields[1] == "拼音"),
              ["释义", "釋義", "解釋", "解释"].contains(fields[2])
                || (fields.count < 5 && ["注释", "注釋", "註釋"].contains(fields[2])),
              fields.count < 4 || fields.last == "拼音",
              fields.count < 5 || ["注释", "注釋", "註釋"].contains(fields[3]) else { throw invalid }
        return fields.count
    }

    // Parse in one pass. Only ASCII tabs and physical CR/LF delimit fields.
    // Quoted tabs, multiline definitions and doubled quotes are content.
    static func parseTSV(_ data: Data) throws -> [[String]] {
        try Task.checkCancellation()
        var width: Int?
        var rows = [[String]](), seen = Set<Data>()
        var row = [String](), field = [UInt8]()
        var quoted = false, closed = false

        func finishField() throws {
            guard row.count < 5, let value = String(bytes: field, encoding: .utf8) else { throw invalid }
            row.append(value)
            field.removeAll(keepingCapacity: true)
            closed = false
        }

        func finishRow() throws {
            try finishField()
            defer { row.removeAll(keepingCapacity: true) }
            guard row.contains(where: { !$0.isEmpty }) else { return }
            guard let width else { width = try columns(row); return }
            guard row.count == width, !row[0].isEmpty else { throw invalid }
            // Swift String equality folds some CJK compatibility ideographs.
            // Compare all source columns byte-for-byte. NUL is rejected below.
            guard seen.insert(Data(row.joined(separator: "\0").utf8)).inserted else { return }
            let note = width == 5 && !row[3].isEmpty ? row[2] + "（" + row[3] + "）" : row[2]
            rows.append([row[0], row[1], note, width == 3 ? "" : row[width - 1]])
        }

        let start = data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        for (offset, byte) in data.dropFirst(start).enumerated() {
            if offset.isMultiple(of: 65536) { try Task.checkCancellation() }
            guard byte != 0 else { throw invalid }
            if quoted {
                if byte == 34 { quoted = false; closed = true }
                else { field.append(byte) }
            } else if byte == 34 && (field.isEmpty || closed) {
                if closed { field.append(byte) }
                closed = false
                quoted = true
            } else if byte == 9 {
                try finishField()
            } else if byte == 10 || byte == 13 {
                if !field.isEmpty || !row.isEmpty || closed { try finishRow() }
            } else {
                guard !closed else { throw invalid }
                field.append(byte)
            }
        }
        guard !quoted else { throw invalid }
        if !field.isEmpty || !row.isEmpty || closed { try finishRow() }
        guard !rows.isEmpty else { throw invalid }
        return rows
    }
}

actor WordStore {
    static let shared: WordStore = {
        var url = URL.applicationSupportDirectory.appendingPathComponent("wordlists.sqlite")
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--word-fixture") {
            url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        }
        #endif
        return WordStore(url: url, visibleSources: WordSource.enabled)
    }()

    private let url: URL
    private let visiblePrefixes: [String]

    init(url: URL, visibleSources: [WordSource] = WordSource.allCases) {
        self.url = url
        visiblePrefixes = visibleSources.map { $0.rawValue + "/" }
    }

    private func isVisible(_ id: String) -> Bool {
        visiblePrefixes.contains { id.hasPrefix($0) }
    }

    private func database(at file: URL? = nil) throws -> SQLiteConnection {
        let url = file ?? self.url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE TABLE IF NOT EXISTS sources (id TEXT PRIMARY KEY, data TEXT)")
        _ = try db.rows("CREATE TABLE IF NOT EXISTS words (source TEXT, head TEXT, ipa TEXT, note TEXT, spelling TEXT, searchable TEXT)")
        _ = try db.rows("CREATE INDEX IF NOT EXISTS word_source ON words(source)")
        return db
    }

    func installed() throws -> [WordTable] {
        try database().rows("SELECT id,data FROM sources ORDER BY id").compactMap {
            guard let id = $0["id"], isVisible(id) else { return nil }
            return try JSONDecoder().decode(WordTable.self, from: Data(($0["data"] ?? "").utf8))
        }
    }
    // Refresh profiles without deleting or replacing any local word entries.
    func refreshProfiles(_ catalog: [WordTable]) throws -> [WordTable] {
        let online = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        var local = try installed()
        let db = try database()
        try db.transaction {
            for i in local.indices {
                guard var item = online[local[i].id], !item.needsDownload(over: local[i]) else { continue }
                item.count = local[i].count
                if item.gitBlob == nil { item.gitBlob = local[i].gitBlob }
                guard item != local[i] else { continue }
                let data = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
                _ = try db.rows("UPDATE sources SET data=? WHERE id=?", [data, item.id])
                local[i] = item
            }
        }
        return local
    }

    func remove(_ ids: Set<String>) throws {
        let ids = ids.filter { isVisible($0) }
        guard !ids.isEmpty else { return }
        let db = try database()
        try db.transaction {
            for id in ids {
                _ = try db.rows("DELETE FROM words WHERE source=?", [id])
                _ = try db.rows("DELETE FROM sources WHERE id=?", [id])
            }
        }
        for id in ids where id.hasPrefix(WordSource.atlas.rawValue + "/") { AtlasDownload.discard(id) }
    }

    // Check the selected archives before deletion and again on restore. Never
    // accept a partial batch or silently discard rows from a hidden source.
    private var invalidBackup: DictionaryFailure { DictionaryFailure(message: ui("備份資料不完整，無法還原。")) }

    private func withdrawnTables(_ db: SQLiteConnection, schema: String) throws -> [WordTable] {
        guard try db.rows("PRAGMA \(schema).quick_check").first?.values.first == "ok" else { throw invalidBackup }
        let fields = Set(try db.rows("PRAGMA \(schema).table_info(words)").compactMap { $0["name"] })
        guard fields.isSuperset(of: ["source", "head", "ipa", "note", "spelling", "searchable"]) else { throw invalidBackup }
        let records = try db.rows("""
            SELECT id, data, (SELECT count(*) FROM \(schema).words WHERE source = s.id) AS n
            FROM \(schema).sources AS s ORDER BY id
            """)
        let decoder = JSONDecoder()
        var tables = [WordTable](), ids = Set<String>(), total = 0
        for record in records {
            guard let id = record["id"], isVisible(id), ids.insert(id).inserted,
                  let data = record["data"], let table = try? decoder.decode(WordTable.self, from: Data(data.utf8)),
                  table.id == id, let n = Int(record["n"] ?? ""), n > 0,
                  table.count == nil || table.count == n else { throw invalidBackup }
            tables.append(table)
            total += n
        }
        guard !tables.isEmpty,
              try db.rows("SELECT count(*) AS n FROM \(schema).words").first?["n"] == String(total)
        else { throw invalidBackup }
        return tables
    }

    func backupWithdrawn(_ ids: Set<String>, to url: URL) throws -> [String] {
        let selected = ids.filter { isVisible($0) }
        guard !selected.isEmpty else { return [] }
        return try copyWithdrawn(selected, from: self.url, to: url)
    }

    func backupWithdrawn(individually destinations: [String: DeletedTableFiles]) throws -> [String: String] {
        guard destinations.keys.allSatisfy(isVisible) else { throw invalidBackup }
        var names = [String: String]()
        for (id, files) in destinations {
            guard let name = try copyWithdrawn([id], from: url, to: files.database).first else { throw invalidBackup }
            names[id] = name
        }
        return names
    }

    // Split old archives by the original source IDs, even if the user has
    // downloaded a newer copy of a word list since deleting it.
    func splitWithdrawn(_ source: DeletedTableFiles, into destinations: [DeletedTableFiles]) throws -> [String] {
        let tables: [WordTable]
        do {
            let db = try SQLiteConnection(url: source.database)
            db.enableCancellation()
            tables = try withdrawnTables(db, schema: "main").sorted {
                $0.name == $1.name ? $0.id < $1.id : $0.name < $1.name
            }
        } catch is DictionaryFailure { throw invalidBackup }
        guard tables.count == destinations.count else { throw invalidBackup }
        for (table, files) in zip(tables, destinations) {
            let names = try copyWithdrawn([table.id], from: source.database, to: files.database)
            guard names == [table.name] else { throw invalidBackup }
        }
        return tables.map(\.name)
    }

    private func copyWithdrawn(_ selected: Set<String>, from source: URL, to url: URL) throws -> [String] {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url, options: .withoutOverwriting)
        do {
            let db = try database(at: url)
            db.enableCancellation()
            try db.attachReadOnly(source, as: "installed")
            var names = [String]()
            try db.transaction {
                for id in selected {
                    _ = try db.rows("INSERT INTO main.sources SELECT id,data FROM installed.sources WHERE id=?", [id])
                    // Retain original row order and normalized search strings
                    // without materializing the vocabulary in Swift.
                    _ = try db.rows("""
                        INSERT INTO main.words(rowid,source,head,ipa,note,spelling,searchable)
                        SELECT rowid,source,head,ipa,note,spelling,searchable FROM installed.words WHERE source=?
                        """, [id])
                }
                let tables = try withdrawnTables(db, schema: "main")
                guard tables.count == selected.count else { throw invalidBackup }
                names = tables.map(\.name).sorted()
            }
            return names
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func restoreWithdrawn(from url: URL) throws {
        let db = try database()
        db.enableCancellation()
        do { try db.attachReadOnly(url, as: "archive") }
        catch is DictionaryFailure { throw invalidBackup }
        try db.transaction {
            let tables: [WordTable]
            do { tables = try withdrawnTables(db, schema: "archive") }
            catch is DictionaryFailure { throw invalidBackup }
            let local = Set(try db.rows("SELECT id FROM main.sources").compactMap { $0["id"] })
            guard local.isDisjoint(with: tables.map(\.id)) else {
                throw DictionaryFailure(message: ui("已有同名資料，請先處理後再還原。"))
            }
            _ = try db.rows("INSERT INTO main.sources SELECT id,data FROM archive.sources")
            // Local row IDs may have been reused since deletion.
            _ = try db.rows("""
                INSERT INTO main.words(source,head,ipa,note,spelling,searchable)
                SELECT source,head,ipa,note,spelling,searchable FROM archive.words ORDER BY rowid
                """)
        }
    }

    func replace(_ table: WordTable, rows: [[String]]) throws {
        guard !rows.isEmpty else { throw WordFeed.invalid }
        let db = try database()
        var saved = table
        saved.count = rows.count
        let data = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        try db.transaction {
            _ = try db.rows("DELETE FROM words WHERE source=?", [table.id])
            try db.batch("INSERT INTO words VALUES (?,?,?,?,?,?)") { insert in
                for row in rows {
                    guard row.count == 4 else { throw WordFeed.invalid }
                    let search = normalized(row.joined(separator: "\n"))
                    try insert([table.id] + row + [search])
                }
            }
            _ = try db.rows("INSERT OR REPLACE INTO sources VALUES (?,?)", [table.id, data])
        }
        if table.source == .atlas { AtlasDownload.discard(table.id) }
    }

    private func normalized(_ value: String) -> String {
        value.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? value
    }

    func search(_ query: WordQuery, offset: Int = 0, limit: Int = 200, includeMapNotes: Bool = false,
                afterID: Int64? = nil) throws -> WordMatches {
        try lookup(query, offset: offset, limit: limit, includeMapNotes: includeMapNotes, afterID: afterID)
    }

    func exportWords(_ query: WordQuery) throws -> Data {
        var data = Data("#詞語\t音標\t解釋\t拼音\n".utf8)
        _ = try lookup(query, offset: 0, limit: Int.max, includeMapNotes: false, afterID: nil) { entry in
            data.append(contentsOf: entry.tsvLine.utf8)
            data.append(10)
        }
        return data
    }

    private func lookup(_ query: WordQuery, offset: Int, limit: Int, includeMapNotes: Bool,
                        afterID: Int64?, export: ((WordEntry) -> Void)? = nil) throws -> WordMatches {
        guard !query.text.utf8.contains(0), query.exact?.utf8.contains(0) != true else { return WordMatches() }
        let db = try database()
        db.enableCancellation()
        var matches = WordMatches()
        let names = query.pointNames.isEmpty ? WordDirectory(try installed(), reference: []).pointNames : query.pointNames
        let points = names.filter { isVisible($0.key) && (query.tables?.contains($0.value) ?? true) }
        guard !points.isEmpty else { return matches }

        // Feed exports directly from SQLite. Avoid buffering all row dictionaries
        // and all decoded entries alongside the output data.
        func readEntries(_ sql: String, _ args: [String]) throws {
            try db.forEachRow(sql, args) { row in
                guard let id = Int64(row["entryID"] ?? ""), let table = row["point"], let head = row["head"] else {
                    throw WordFeed.invalid
                }
                let entry = WordEntry(id: id, tableID: table, head: head, ipa: row["ipa"] ?? "",
                                      note: row["note"] ?? "", spelling: row["spelling"] ?? "")
                if let export { export(entry) } else { matches.entries.append(entry) }
            }
        }

        // A complete, unmerged word list is already in (source, rowid) index
        // order. Seek past the last visible row instead of sorting every page.
        if query.sourceOrder, query.text.isEmpty, query.exact == nil, points.count == 1,
           let (archive, point) = points.first {
            if offset == 0, export == nil,
               let n = try db.rows("SELECT count(*) AS n FROM words WHERE source=?", [archive]).first?["n"],
               let count = Int(n), count > 0 { matches.counts[point] = count }
            guard limit > 0 else { return matches }
            var sql = "SELECT rowid AS entryID,? AS point,head,ipa,note,spelling FROM words WHERE source=?"
            var args = [point, archive]
            var skip = offset
            if offset > 0, let afterID {
                sql += " AND rowid>?"
                args.append(String(afterID))
                skip = 0
            }
            try readEntries(sql + " ORDER BY rowid LIMIT ? OFFSET ?", args + [String(limit), String(skip)])
            return matches
        }

        var clauses = [String](), args = [String]()
        let multiplicity = Dictionary(grouping: points.values, by: { $0 }).mapValues(\.count)
        _ = try db.rows("CREATE TEMP TABLE lookup (archive TEXT PRIMARY KEY, point TEXT NOT NULL, merged INTEGER)")
        try db.batch("INSERT INTO lookup VALUES (?,?,?)") { insert in
            for (id, point) in points {
                try insert([id, point, multiplicity[point] == 1 ? "0" : "1"])
            }
        }
        if let exact = query.exact {
            clauses.append("head=?")
            args.append(exact)
        }
        // The merged search field includes IPA in spellings and definitions
        // as well as the IPA column. Keep existing downloads searchable as-is.
        var seen = Set<Data>()
        let parts = query.text.split(whereSeparator: { $0.isWhitespace })
            .map { normalized(String($0)) }.filter { seen.insert(Data($0.utf8)).inserted }
        if parts.count <= 32 {
            for part in parts {
                clauses.append(PronunciationTerm(part).predicate(column: "searchable", bindings: &args))
            }
        } else {
            // Bound expression depth and variable count, including the
            // duplicated filters for single and overlapping archives.
            let terms = parts.map { PronunciationTerm($0).text }
            let pairs = PronunciationTerm.pairs.filter { _, plain in terms.contains { $0.contains(plain) } }
            let column = PronunciationTerm.foldedColumn("searchable", using: pairs)
            clauses.append("""
                NOT EXISTS (SELECT 1 FROM json_each(?) part WHERE NOT EXISTS (
                    SELECT 1 FROM json_each(part.value) term WHERE instr(\(column),term.value)>0))
                """)
            args.append(String(decoding: try JSONEncoder().encode(terms.map(SearchSpellings.forms)), as: UTF8.self))
        }
        // Only overlapping archives need a grouping sort. Start with the small
        // selection so SQLite can seek each archive via word_source.
        let filter = clauses.isEmpty ? "" : " AND " + clauses.joined(separator: " AND ")
        let fields = ",point,head,ipa,note,spelling FROM lookup CROSS JOIN words w ON w.source=archive WHERE merged="
        let single = "SELECT w.rowid AS entryID" + fields + "0" + filter
        let merged = "SELECT min(w.rowid) AS entryID" + fields + "1" + filter + " GROUP BY point,head,ipa,note,spelling"
        let union = "(" + single + " UNION ALL " + merged + ")"
        args = args + args
        let order = query.sourceOrder ? "entryID" : (query.byLanguage ? "point,head,entryID" : "head,point,entryID")
        // Only an explicit search can expand notes. Keep the initial all-words
        // overview, on-tap displays and list pagination on the count-only path.
        if includeMapNotes, limit == 0, offset == 0, !clauses.isEmpty {
            let annotated = """
                SELECT point, count(*) AS n,
                       group_concat(CASE WHEN note <> '' THEN head || '  ' || note END, char(10)) AS notes
                FROM (SELECT point,head,note FROM \(union) ORDER BY point,head,entryID)
                GROUP BY point
                """
            for row in try db.rows(annotated, args) {
                guard let name = row["point"], let count = Int(row["n"] ?? "") else { continue }
                matches.counts[name] = count
                if let notes = row["notes"], !notes.isEmpty { matches.mapNotes[name] = notes }
            }
            return matches
        }
        if offset == 0, export == nil {
            // Count single-source points by archive using the word_source index.
            // Only merged points need full entries for de-duplication.
            let counts = "SELECT point,(SELECT count(*) FROM words w WHERE w.source=archive" + filter
                + ") AS n FROM lookup WHERE merged=0 UNION ALL SELECT point,count(*) AS n FROM ("
                + merged + ") GROUP BY point"
            for row in try db.rows(counts, args) {
                if let id = row["point"], let count = Int(row["n"] ?? ""), count > 0 { matches.counts[id] = count }
            }
        }
        guard limit > 0 else { return matches }
        let sql = "SELECT * FROM " + union + " ORDER BY " + order + " LIMIT ? OFFSET ?"
        try readEntries(sql, args + [String(limit), String(offset)])
        return matches
    }
}
