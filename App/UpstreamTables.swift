import Foundation
import CryptoKit

struct UpstreamRateLimit: LocalizedError {
    var errorDescription: String? { "GitHub 暫時限制請求，請稍後重試；離線資料不受影響" }
}

// Read the Android repository's normalized output, pinned to one commit per refresh.
enum UpstreamTables {
    static let repository = "https://github.com/osfans/MCPDict"
    struct Tree: Decodable {
        let sha: String
        let truncated: Bool?
        let tree: [Entry]
    }
    struct Entry: Decodable {
        let path: String
        let type: String
        let sha: String
        let size: Int64?
    }
    // Table bodies are persisted in the verified database; HTTP caching would
    // retain a redundant second copy and expand memory on large downloads.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()
    static func response(_ url: URL) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90)
        request.setValue("MCPDict-iOS", forHTTPHeaderField: "User-Agent")
        return try await session.data(for: request)
    }
    static func get(_ url: URL, limit: Int = 20_000_000) async throws -> Data {
        let (data, response) = try await response(url)
        let code = (response as? HTTPURLResponse)?.statusCode
        let remaining = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-RateLimit-Remaining")
        if code == 429 || (code == 403 && remaining == "0") { throw UpstreamRateLimit() }
        guard code == 200, data.count <= limit else {
            throw DictionaryFailure(message: "無法取得上游字表（HTTP \(code ?? 0)），請稍後重試")
        }
        return data
    }
    static func catalog(cached: TableCatalog? = nil, progress: @escaping @Sendable (Double) async -> Void = { _ in }, fetch: @escaping @Sendable (URL) async throws -> Data = { try await UpstreamTables.get($0) }) async throws -> TableCatalog {
        await progress(0)
        struct Head: Decodable { let sha: String }
        let head = try JSONDecoder().decode(Head.self, from: await fetch(URL(string: "https://api.github.com/repos/osfans/MCPDict/commits/master")!))
        guard head.sha.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil else { throw DictionaryFailure(message: "上游版本格式錯誤") }
        await progress(0.15)
        if let cached, cached.sourceCommit == head.sha { try cached.validate(); await progress(1); return cached }
        let base = URL(string: "https://raw.githubusercontent.com/osfans/MCPDict/\(head.sha)/tools/tables/output/")!
        async let treeData = fetch(URL(string: "https://api.github.com/repos/osfans/MCPDict/git/trees/\(head.sha)?recursive=1")!)
        async let detailsData = fetch(base.appendingPathComponent("_詳情.json"))
        let tree = try JSONDecoder().decode(Tree.self, from: await treeData)
        await progress(0.5)
        guard tree.truncated != true else { throw DictionaryFailure(message: "上游目錄過大，無法安全取得完整字表清單") }
        guard let metadata = try JSONSerialization.jsonObject(with: await detailsData) as? [String: [String: Any]] else { throw DictionaryFailure(message: "上游分區資料格式變更") }
        await progress(0.8)
        let prefix = "tools/tables/output/"
        let sourcePaths = Set(tree.tree.filter { $0.type == "blob" }.map(\.path))
        var tables = [TablePackage]()
        for entry in tree.tree where entry.type == "blob" && entry.path.hasPrefix(prefix) && entry.path.hasSuffix(".tsv") {
            let filename = String(entry.path.dropFirst(prefix.count))
            guard !filename.contains("/"), let size = entry.size, size > 0 else { continue }
            let name = String(filename.dropLast(4))
            guard let info = metadata[name] else { continue }
            func value(_ key: String) -> String { info[key] as? String ?? "" }
            func path(_ key: String) -> [String] {
                let parts = value(key).components(separatedBy: "－").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                return parts.isEmpty ? ["未分類"] : parts
            }
            let admin = ["省", "市", "縣", "鎮", "村", "自然村"].map(value).filter { !$0.isEmpty }
            let id = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined().prefix(24)
            // Stable cache identity changes only when this source blob changes.
            let identity = SHA256.hash(data: Data(("tsv-v1:" + entry.sha).utf8)).map { String(format: "%02x", $0) }.joined()
            var fields = metadataStrings(info)
            let sourceName = value("文件名")
            let sourcePath = "tools/tables/data/" + sourceName
            let convertedPath = "tools/tables/data/" + (sourceName as NSString).deletingPathExtension + ".tsv"
            let linkedPath = sourcePaths.contains(sourcePath) ? sourcePath :
                sourcePaths.contains(convertedPath) ? convertedPath : prefix + filename
            if !sourceName.isEmpty {
                fields["文件網址"] = URL(string: "https://github.com/osfans/MCPDict/blob/\(head.sha)/")!.appendingPathComponent(linkedPath).absoluteString
            }
            tables.append(TablePackage(id: String(id), name: name, fullName: value("語言"), atlas: path("地圖集二分區"), dictionary: path("音典分區"), administrative: admin.isEmpty ? ["未標註行政區"] : admin, source: value("字表來源"), sourceCommit: head.sha, recordCount: 0, size: size, sha256: identity, url: base.appendingPathComponent(filename), metadata: fields, location: TableLocation.parse(value("經緯度")), atlasColor: value("地圖集二顏色"), dictionaryColor: value("音典顏色"), format: "upstream-tsv-v1", gitBlob: entry.sha))
        }
        guard !tables.isEmpty else { throw DictionaryFailure(message: "上游目錄沒有可用字表") }
        let catalog = TableCatalog(schemaVersion: 1, version: head.sha, sourceRepository: repository, sourceCommit: head.sha, scope: "直接連接安卓上游 · \(tables.count) 份字表 · \(head.sha.prefix(7))", tables: tables.sorted { $0.name < $1.name })
        try catalog.validate()
        await progress(1)
        return catalog
    }

    static func metadataStrings(_ info: [String: Any]) -> [String: String] {
        info.mapValues { value in
            if let string = value as? String { return string }
            if let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]), let string = String(data: data, encoding: .utf8) { return string }
            return String(describing: value)
        }
    }

    static func importTSV(_ data: Data, table: TablePackage, to file: URL) throws {
        var hash = Insecure.SHA1()
        hash.update(data: Data("blob \(data.count)\0".utf8))
        hash.update(data: data)
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard data.count == table.size, digest == table.gitBlob, let text = String(data: data, encoding: .utf8) else {
            throw DictionaryFailure(message: "\(table.name)：上游檔案大小、Git 雜湊或編碼校驗失敗")
        }
        let db = try SQLiteConnection(url: file, readOnly: false)
        db.enableCancellation()
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋, tokenize='unicode61 remove_diacritics 0', columnsize=0)")
        _ = try db.rows("CREATE VIRTUAL TABLE info USING fts5(簡稱, 語言)")
        _ = try db.rows("CREATE VIRTUAL TABLE mcpdict USING fts5(漢字)")
        _ = try db.rows("INSERT INTO info VALUES (?,?)", [table.name, table.fullName])
        _ = try db.rows("BEGIN")
        var count = 0
        try db.batch("INSERT INTO langs VALUES (?,?,?,?)") { insert in
        for rawLine in text.split(separator: "\n") {
            try Task.checkCancellation()
            let line = rawLine.hasSuffix("\r") ? rawLine.dropLast() : rawLine
            if line.isEmpty || line.hasPrefix("#") { continue }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2, !fields[0].isEmpty, !fields[1].isEmpty else { throw DictionaryFailure(message: "\(table.name)：字表行格式不相容") }
            let characters = fields[0].map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: " ")
            try insert([characters, table.name, String(fields[1]), fields.dropFirst(2).joined(separator: "\t")])
            count += 1
        }
        }
        guard count > 0 else { throw DictionaryFailure(message: "\(table.name)：字表沒有讀音") }
        _ = try db.rows("COMMIT")
        try db.validate(requireSample: false)
    }
}
