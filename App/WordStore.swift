import Foundation

enum WordSource: String, Codable, CaseIterable {
    case mcp = "MCPDict", atlas = "方音圖鑑"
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
    var mirrorSHA256: String?

    func needsDownload(over local: WordTable?) -> Bool {
        guard let local else { return true }
        if source == .atlas {
            if let mirrorSHA256, let saved = local.mirrorSHA256, mirrorSHA256 != saved { return true }
            return count != local.count
        }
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
    var total: Int { counts.values.reduce(0, +) }
}

enum WordFeed {
    static let atlas = URL(string: "https://dialects.yzup.top/api/vocabulary/search/")!
    private struct AtlasCatalog: Decodable {
        struct Point: Decodable {
            let location_name: String
            let longitude, latitude: Double
            let entry_count: Int
            let sha256: String?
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

    private static func atlasPoints(_ data: Data, mirrored: Bool) throws -> [WordTable] {
        let response = try JSONDecoder().decode(AtlasCatalog.self, from: data)
        return response.points.compactMap { point in
            let hash = mirrored ? point.sha256?.lowercased() : nil
            if mirrored && (!AtlasMirror.validDigest(hash ?? "")
                || point.entry_count <= 0 || point.location_name.isEmpty) { return nil }
            let area = [point.province, point.city, point.county, point.atlas_region, point.yindian_region]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return WordTable(source: .atlas, name: point.location_name,
                             location: TableLocation(longitude: point.longitude, latitude: point.latitude),
                             area: area, count: point.entry_count, metadata: [
                                "省": point.province ?? "", "市": point.city ?? "", "縣": point.county ?? "",
                                "鎮": point.town ?? "", "村": point.administrative_village ?? "", "自然村": point.natural_village ?? "",
                                "地圖集二分區": point.atlas_region ?? "", "音典分區": point.yindian_region ?? "",
                                "詞表來源": point.vocabulary_source ?? "", "詞表說明": point.description ?? ""
                             ], mirrorSHA256: hash)
        }
    }

    // One optional manifest per refresh. Keep the live catalogue authoritative
    // for renamed points, metadata and counts, even when the mirror is partial.
    static func atlasCatalog(client: AtlasClient = .shared,
                             mirror: AtlasMirror.Loader = AtlasMirror.load,
                             waiting: @escaping AtlasClient.Waiting = { _ in }) async throws -> [WordTable] {
        let snapshot = (try? atlasPoints(await mirror(AtlasMirror.manifest), mirrored: true)) ?? []
        try Task.checkCancellation()
        let byName = Dictionary(grouping: snapshot, by: \.name).compactMapValues { $0.count == 1 ? $0.first : nil }
        do {
            let data = try await client.get(atlas.appendingPathComponent("map-points"), waiting: waiting)
            var points = try atlasPoints(data, mirrored: false)
            guard !points.isEmpty, Set(points.map(\.id)).count == points.count else { throw invalid }
            for i in points.indices {
                if let saved = byName[points[i].name], saved.count == points[i].count {
                    points[i].mirrorSHA256 = saved.mirrorSHA256
                }
            }
            return points
        } catch {
            try Task.checkCancellation()
            guard !byName.isEmpty else { throw error }
            return Array(byName.values)
        }
    }

    static func catalog(_ source: WordSource, waiting: @escaping AtlasClient.Waiting = { _ in }) async throws -> [WordTable] {
        if source == .atlas { return try await atlasCatalog(waiting: waiting) }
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

    static func fetch(_ table: WordTable, client: AtlasClient = .shared,
                      mirror: AtlasMirror.Loader = AtlasMirror.load, allowOrigin: Bool = true,
                      waiting: @escaping AtlasClient.Waiting = { _ in },
                      progress: @Sendable (Double) async -> Void) async throws -> (table: WordTable, rows: [[String]]) {
        try Task.checkCancellation()
        if table.source == .mcp {
            guard let file = table.file, let url = URL(string: file) else { throw invalid }
            return (table, try parseTSV(await get(url)))
        }
        if table.mirrorSHA256 != nil {
            do {
                let rows = try await AtlasMirror.rows(table, using: mirror)
                await progress(1)
                return (table, rows)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                if !allowOrigin { throw error }
            }
        }
        guard allowOrigin else { throw invalid }
        var direct = table
        direct.mirrorSHA256 = nil
        return (direct, try await AtlasDownload.fetch(direct, client: client, waiting: waiting, progress: progress))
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
    #if DEBUG
    static let shared = ProcessInfo.processInfo.arguments.contains("--word-fixture")
        ? WordStore(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) : WordStore()
    #else
    static let shared = WordStore()
    #endif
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
    // Refresh profiles without deleting or replacing any local word entries.
    func refreshProfiles(_ catalog: [WordTable]) throws -> [WordTable] {
        let online = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        var local = try installed()
        let db = try database()
        try db.transaction {
            for i in local.indices {
                guard var item = online[local[i].id], !item.needsDownload(over: local[i]) else { continue }
                item.count = local[i].count
                item.mirrorSHA256 = local[i].mirrorSHA256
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
        let db = try database()
        try db.transaction {
            for id in ids {
                _ = try db.rows("DELETE FROM words WHERE source=?", [id])
                _ = try db.rows("DELETE FROM sources WHERE id=?", [id])
            }
        }
        for id in ids where id.hasPrefix(WordSource.atlas.rawValue + "/") { AtlasDownload.discard(id) }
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

    func search(_ query: WordQuery, offset: Int = 0, limit: Int = 200) throws -> WordMatches {
        let db = try database()
        db.enableCancellation()
        var clauses = [String](), args = [String]()
        let points = query.pointNames.isEmpty ? WordDirectory(try installed(), reference: []).pointNames : query.pointNames
        let multiplicity = Dictionary(grouping: points.values, by: { $0 }).mapValues(\.count)
        _ = try db.rows("CREATE TEMP TABLE lookup (archive TEXT PRIMARY KEY, point TEXT NOT NULL, merged INTEGER)")
        try db.batch("INSERT INTO lookup VALUES (?,?,?)") { insert in
            for (id, point) in points where query.tables?.contains(point) ?? true {
                try insert([id, point, multiplicity[point] == 1 ? "0" : "1"])
            }
        }
        if let exact = query.exact {
            clauses.append("head=?")
            args.append(exact)
        }
        for part in query.text.split(whereSeparator: { $0.isWhitespace }) {
            clauses.append("instr(searchable,?)>0")
            args.append(normalized(String(part)))
        }
        // Only overlapping archives need a grouping sort. Start with the small
        // selection so SQLite can seek each archive via word_source.
        let filter = clauses.isEmpty ? "" : " AND " + clauses.joined(separator: " AND ")
        let source = ",point,head,ipa,note,spelling FROM lookup CROSS JOIN words w ON w.source=archive WHERE merged="
        let union = "(SELECT w.rowid AS entryID" + source + "0" + filter
            + " UNION ALL SELECT min(w.rowid)" + source + "1" + filter + " GROUP BY point,head,ipa,note,spelling)"
        args = args + args
        let order = query.sourceOrder ? "entryID" : (query.byLanguage ? "point,head,entryID" : "head,point,entryID")
        var matches = WordMatches()
        if offset == 0 {
            for row in try db.rows("SELECT point,count(*) AS n FROM " + union + " GROUP BY point", args) {
                if let id = row["point"] { matches.counts[id] = Int(row["n"] ?? "") }
            }
        }
        guard limit > 0 else { return matches }
        let sql = "SELECT * FROM " + union + " ORDER BY " + order + " LIMIT ? OFFSET ?"
        matches.entries = try db.rows(sql, args + [String(limit), String(offset)]).map { row in
            guard let id = Int64(row["entryID"] ?? ""), let table = row["point"], let head = row["head"] else {
                throw WordFeed.invalid
            }
            return WordEntry(id: id, tableID: table, head: head, ipa: row["ipa"] ?? "",
                             note: row["note"] ?? "", spelling: row["spelling"] ?? "")
        }
        return matches
    }
}
