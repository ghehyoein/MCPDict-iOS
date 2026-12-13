import Foundation

enum WordSource: String, Codable, CaseIterable {
    case mcp = "MCPDict", atlas = "方音圖鑑"
    var title: String { self == .mcp ? "MCPDict" : contentUI(rawValue) }
}

struct WordTable: Codable, Identifiable, Hashable {
    let source: WordSource
    let name: String
    let location: TableLocation?
    let area: String
    var file: String?
    var count: Int?
    var id: String { source.rawValue + "/" + name }
    var label: String { name + " · " + source.title }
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
    var tables = Set<String>()
    var byLanguage = false
    var exact: String?
}

struct WordMatches {
    var entries = [WordEntry]()
    var counts = [String: Int]()
    var total: Int { counts.values.reduce(0, +) }
}

enum WordFeed {
    private static let atlas = URL(string: "https://dialects.yzup.top/api/vocabulary/search/")!
    private struct AtlasCatalog: Decodable {
        struct Point: Decodable {
            let location_name: String
            let longitude, latitude: Double
            let entry_count: Int
            let province, city, county, atlas_region, yindian_region: String?
        }
        let points: [Point]
    }
    private struct Page: Decodable {
        struct Item: Decodable {
            let id: Int
            let location_name, standard_word, local_expression, ipa: String
            let notes: String?
        }
        let items: [Item]
        let total, page: Int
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

    static func catalog(_ source: WordSource) async throws -> [WordTable] {
        if source == .atlas {
            let data = try await get(atlas.appendingPathComponent("map-points"))
            let response = try JSONDecoder().decode(AtlasCatalog.self, from: data)
            return response.points.map { point in
                let area = [point.province, point.city, point.county, point.atlas_region, point.yindian_region]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                return WordTable(source: source, name: point.location_name,
                                 location: TableLocation(longitude: point.longitude, latitude: point.latitude),
                                 area: area, count: point.entry_count)
            }
        }
        struct Commit: Decodable { let sha: String }
        let api = URL(string: "https://api.github.com/repos/osfans/MCPDict/commits/master")!
        let commit = try JSONDecoder().decode(Commit.self, from: await get(api))
        guard commit.sha.count == 40, commit.sha.allSatisfy(\.isHexDigit) else { throw invalid }
        let base = URL(string: "https://raw.githubusercontent.com/osfans/MCPDict/\(commit.sha)/wordtools/tables/")!
        let data = try await get(base.appendingPathComponent("_詞表檔案.json"))
        guard let catalog = try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { throw invalid }
        return try catalog.map { name, fields in
            guard let file = fields["文件名"] as? String, file.hasSuffix(".tsv"), !file.contains("/") else { throw invalid }
            let area = ["地點", "地圖集二分區", "音典分區"].compactMap { fields[$0] as? String }.joined(separator: " · ")
            return WordTable(source: source, name: name, location: TableLocation.parse(fields["經緯度"] as? String ?? ""),
                             area: area, file: base.appendingPathComponent("data").appendingPathComponent(file).absoluteString)
        }
    }

    static func fetch(_ table: WordTable, progress: @Sendable (Double) async -> Void) async throws -> [[String]] {
        if table.source == .mcp {
            guard let file = table.file, let url = URL(string: file) else { throw invalid }
            return try parseTSV(await get(url))
        }
        var rows = [[String]](), seen = Set<Int>()
        var page = 1
        repeat {
            try Task.checkCancellation()
            var url = URLComponents(url: atlas.appendingPathComponent("entries"), resolvingAgainstBaseURL: false)!
            url.queryItems = [URLQueryItem(name: "locations", value: table.name), URLQueryItem(name: "page", value: String(page)),
                              URLQueryItem(name: "page_size", value: "200")]
            guard let endpoint = url.url else { throw invalid }
            let data = try await get(endpoint)
            let result = try JSONDecoder().decode(Page.self, from: data)
            guard result.page == page, !result.items.isEmpty, result.total == table.count else { throw invalid }
            for item in result.items {
                guard item.location_name == table.name, seen.insert(item.id).inserted else { throw invalid }
                let notes = item.notes ?? ""
                let definition = [item.standard_word, notes == item.standard_word ? "" : notes].filter { !$0.isEmpty }.joined(separator: " · ")
                rows.append([item.local_expression, item.ipa, definition, ""])
            }
            await progress(Double(rows.count) / Double(max(1, result.total)))
            page += 1
        } while rows.count < (table.count ?? 0)
        guard rows.count == table.count else { throw invalid }
        return rows
    }

    // Quoted fields may contain tabs, doubled quotes and multiple lines.
    static func parseTSV(_ data: Data) throws -> [[String]] {
        guard let text = String(data: data, encoding: .utf8) else { throw invalid }
        var rows = [[String]](), row = [String](), field = ""
        var quoted = false, closed = false
        for c in text + "\n" {
            if quoted {
                if c == "\"" { quoted = false; closed = true }
                else { field.append(c) }
            } else if c == "\"" && (field.isEmpty || closed) {
                if closed { field.append(c) }
                closed = false
                quoted = true
            } else if c == "\t" || c.isNewline {
                row.append(field)
                field = ""
                closed = false
                if c.isNewline {
                    if row.contains(where: { !$0.isEmpty }) {
                        guard row.count == 4 else { throw invalid }
                        rows.append(row)
                    }
                    row = []
                    if rows.count.isMultiple(of: 512) { try Task.checkCancellation() }
                }
            } else { field.append(c) }
        }
        guard !quoted, rows.count > 1, rows.removeFirst() == ["詞語", "音標", "解釋", "拼音"] else { throw invalid }
        var seen = Set<[String]>()
        return rows.filter { !$0[0].isEmpty && seen.insert($0).inserted }
    }
}

actor WordStore {
    static let shared = WordStore()
    private let url: URL
    init(url: URL = URL.applicationSupportDirectory.appendingPathComponent("wordlists.sqlite")) { self.url = url }

    private func database() throws -> SQLiteConnection {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE TABLE IF NOT EXISTS sources (id TEXT PRIMARY KEY, data TEXT)")
        _ = try db.rows("CREATE TABLE IF NOT EXISTS words (source TEXT, head TEXT, ipa TEXT, note TEXT, spelling TEXT, searchable TEXT)")
        _ = try db.rows("CREATE INDEX IF NOT EXISTS word_source ON words(source)")
        return db
    }

    func installed() throws -> [WordTable] {
        try database().rows("SELECT data FROM sources ORDER BY id").map {
            try JSONDecoder().decode(WordTable.self, from: Data(($0["data"] ?? "").utf8))
        }
    }
    func remove(_ ids: Set<String>) throws {
        let db = try database()
        try db.transaction {
            for id in ids {
                _ = try db.rows("DELETE FROM words WHERE source=?", [id])
                _ = try db.rows("DELETE FROM sources WHERE id=?", [id])
            }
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
    }

    private func normalized(_ value: String) -> String {
        value.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? value
    }

    func search(_ query: WordQuery, offset: Int = 0, limit: Int = 200) throws -> WordMatches {
        let db = try database()
        db.enableCancellation()
        var clauses = [String](), args = [String]()
        if !query.tables.isEmpty {
            clauses.append("source IN (SELECT value FROM json_each(?))")
            args.append(String(decoding: try JSONEncoder().encode(query.tables), as: UTF8.self))
        }
        if let exact = query.exact {
            clauses.append("head=?")
            args.append(exact)
        }
        for part in query.text.split(whereSeparator: { $0.isWhitespace }) {
            clauses.append("instr(searchable,?)>0")
            args.append(normalized(String(part)))
        }
        let filter = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let order = query.byLanguage ? "source,head,rowid" : "head,source,rowid"
        var matches = WordMatches()
        if offset == 0 {
            for row in try db.rows("SELECT source,count(*) AS n FROM words" + filter + " GROUP BY source", args) {
                if let id = row["source"] { matches.counts[id] = Int(row["n"] ?? "") }
            }
        }
        guard limit > 0 else { return matches }
        let sql = "SELECT rowid,source,head,ipa,note,spelling FROM words" + filter + " ORDER BY " + order + " LIMIT ? OFFSET ?"
        matches.entries = try db.rows(sql, args + [String(limit), String(offset)]).map { row in
            guard let id = Int64(row["rowid"] ?? ""), let table = row["source"], let head = row["head"] else {
                throw WordFeed.invalid
            }
            return WordEntry(id: id, tableID: table, head: head, ipa: row["ipa"] ?? "",
                             note: row["note"] ?? "", spelling: row["spelling"] ?? "")
        }
        return matches
    }
}
