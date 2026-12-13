import Foundation
import CryptoKit

// The public Atlas API has its own quota. Share pacing between points, not
// between a word list and unrelated GitHub downloads.
actor AtlasClient {
    typealias Waiting = @Sendable (Date?) async -> Void
    typealias Transport = @Sendable (URL) async throws -> (Data, URLResponse)
    static let shared = AtlasClient()

    struct RateLimit: LocalizedError {
        let code: Int
        var errorDescription: String? {
            ui("方音圖鑑暫時限制請求，請稍後重試。") + " (HTTP \(code))"
        }
    }

    private let transport: Transport
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var nextRequest = Date.distantPast
    private var spacing: TimeInterval = 1.2
    private var blocked: (until: Date, code: Int)?

    init(transport: @escaping Transport = { try await UpstreamTables.response($0) },
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.transport = transport
        self.sleep = sleep
    }

    static func delay(_ response: HTTPURLResponse, at now: Date, attempt: Int) -> TimeInterval {
        if let value = response.value(forHTTPHeaderField: "Retry-After") {
            if let seconds = TimeInterval(value), seconds.isFinite { return max(1, seconds) }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(secondsFromGMT: 0)
            format.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
            if let date = format.date(from: value) { return max(1, date.timeIntervalSince(now)) }
        }
        if let value = response.value(forHTTPHeaderField: "X-RateLimit-Reset"),
           let reset = TimeInterval(value), reset.isFinite, reset > now.timeIntervalSince1970 {
            return reset - now.timeIntervalSince1970 + 1
        }
        return 30 * pow(2, Double(min(3, attempt)))
    }

    func get(_ url: URL, waiting: @escaping Waiting = { _ in }) async throws -> Data {
        var limits = 0, transient = 0
        while true {
            try Task.checkCancellation()
            if let limit = blocked, limit.until > Date() {
                let delay = limit.until.timeIntervalSinceNow
                guard delay <= 600 else { throw RateLimit(code: limit.code) }
                await waiting(limit.until)
                try await sleep(max(0, delay))
                await waiting(nil)
                blocked = nil
            }
            let remaining = nextRequest.timeIntervalSinceNow
            if remaining > 0 { try await sleep(remaining) }
            try Task.checkCancellation()
            nextRequest = Date().addingTimeInterval(spacing)
            let data: Data, response: URLResponse
            do { (data, response) = try await transport(url) }
            catch {
                try Task.checkCancellation()
                guard transient < 2, let error = error as? URLError,
                      [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(error.code)
                else { throw error }
                transient += 1
                try await sleep(Double(transient * 2))
                continue
            }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw WordFeed.invalid }
            let code = http.statusCode
            if code == 429 || (code == 403 && http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0") {
                let now = Date()
                let delay = Self.delay(http, at: now, attempt: limits)
                blocked = (now.addingTimeInterval(delay), code)
                spacing = min(8, spacing * 2)
                guard limits < 4 else { throw RateLimit(code: code) }
                limits += 1
                continue
            }
            if (code == 408 || (500...599).contains(code)), transient < 2 {
                transient += 1
                let delay = http.value(forHTTPHeaderField: "Retry-After") == nil
                    ? Double(transient * 2) : Self.delay(http, at: Date(), attempt: transient)
                guard delay <= 600 else { throw DictionaryFailure(message: "方音圖鑑 (HTTP \(code))") }
                try await sleep(delay)
                continue
            }
            guard code == 200 else { throw DictionaryFailure(message: "方音圖鑑 (HTTP \(code))") }
            guard data.count <= 20_000_000 else { throw WordFeed.invalid }
            return data
        }
    }
}

// A mirror file is a single Atlas entries response covering the full point.
// Its digest is the only part of the path supplied by the manifest.
enum AtlasMirror {
    typealias Loader = @Sendable (URL) async throws -> Data
    static let root = URL(string: "https://raw.githubusercontent.com/ghehyoein/Chinese-Dialect-Atlas-Release/main/vocabulary/")!
    static let manifest = root.appendingPathComponent("map-points.json")
    static let load: Loader = { url in
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: url == manifest ? 6 : 30)
        request.setValue("MCPDict-iOS", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= (url == manifest ? 2_000_000 : 32_000_000) else { throw WordFeed.invalid }
        return data
    }

    static func validDigest(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    private struct Snapshot: Decodable { let items: [AtlasDownload.Item] }

    static func rows(_ table: WordTable, using loader: Loader) async throws -> [[String]] {
        guard let digest = table.mirrorSHA256, validDigest(digest),
              let count = table.count, count > 0 else { throw WordFeed.invalid }
        let data = try await loader(root.appendingPathComponent(digest + ".json"))
        try Task.checkCancellation()
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw WordFeed.invalid
        }
        let items = try JSONDecoder().decode(Snapshot.self, from: data).items
        guard items.count == count else { throw WordFeed.invalid }
        var seen = Set<Int>()
        return try items.map { item in
            try Task.checkCancellation()
            guard item.location_name == table.name, seen.insert(item.id).inserted else { throw WordFeed.invalid }
            return item.row
        }
    }
}

enum AtlasDownload {
    struct Item: Codable, Equatable {
        let id: Int
        let location_name, standard_word, local_expression, ipa: String
        let notes: String?

        var row: [String] {
            let note = notes ?? ""
            let definition = [standard_word, note == standard_word ? "" : note].filter { !$0.isEmpty }.joined(separator: " · ")
            return [local_expression, ipa, definition, ""]
        }
    }

    private struct Page: Codable, Equatable {
        let items: [Item]
        let page: Int
        let total: Int?
        let has_more: Bool?
    }

    static func ordered(_ tables: [WordTable]) -> [WordTable] {
        // Finish single-file downloads first. An Atlas point with hundreds
        // of pages should not hold every small word list behind it.
        tables.sorted {
            if $0.source == .atlas, $1.source == .atlas, ($0.mirrorSHA256 == nil) != ($1.mirrorSHA256 == nil) {
                return $0.mirrorSHA256 != nil
            }
            let a = $0.source == .atlas ? ($0.count ?? 0) : -1
            let b = $1.source == .atlas ? ($1.count ?? 0) : -1
            return a == b ? $0.id < $1.id : a < b
        }
    }

    static func directory(_ id: String) -> URL {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.cachesDirectory.appendingPathComponent("WordDownloads", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }

    static func discard(_ id: String) {
        try? FileManager.default.removeItem(at: directory(id))
    }

    // Only validated complete pages are cached. The final database transaction
    // still replaces an entire archive, so a partial download never goes live.
    static func fetch(_ table: WordTable, client: AtlasClient = .shared, cache: URL? = nil,
                      waiting: @escaping AtlasClient.Waiting = { _ in },
                      progress: @Sendable (Double) async -> Void) async throws -> [[String]] {
        guard let total = table.count, total > 0 else { throw WordFeed.invalid }
        let root = cache ?? directory(table.id)
        let pageSize = 200
        let pages = (total - 1) / pageSize + 1
        let decoder = JSONDecoder()
        var rows = [[String]](), seen = Set<Int>()
        var resume = pages > 1
        for page in 1...pages {
            try Task.checkCancellation()
            let file = root.appendingPathComponent("\(page).json")
            let cached: Page? = resume ? (try? decoder.decode(Page.self, from: Data(contentsOf: file))) : nil
            func valid(_ value: Page) -> Bool {
                value.page == page && (value.total ?? total) == total
                    && value.items.count == min(pageSize, total - rows.count)
                    && (value.has_more ?? (page < pages)) == (page < pages)
                    && value.items.allSatisfy { $0.location_name == table.name && !seen.contains($0.id) }
                    && Set(value.items.map(\.id)).count == value.items.count
            }
            let result: Page
            // Atlas orders by descending entry ID. Recheck the first page
            // before reusing any saved pages, even if the count is unchanged.
            if page > 1, let cached, valid(cached) {
                result = cached
            } else {
                var url = URLComponents(url: WordFeed.atlas.appendingPathComponent("entries"), resolvingAgainstBaseURL: false)!
                url.queryItems = [URLQueryItem(name: "locations", value: table.name),
                                  URLQueryItem(name: "page", value: String(page)),
                                  URLQueryItem(name: "page_size", value: String(pageSize)),
                                  URLQueryItem(name: "defer_total", value: "true")]
                guard let endpoint = url.url else { throw WordFeed.invalid }
                let data = try await client.get(endpoint, waiting: waiting)
                result = try decoder.decode(Page.self, from: data)
                guard valid(result) else {
                    try? FileManager.default.removeItem(at: root)
                    throw WordFeed.invalid
                }
                if resume && page == 1 && cached?.items != result.items {
                    resume = false
                    try? FileManager.default.removeItem(at: root)
                }
                if page < pages && cached?.items != result.items {
                    // A cache write failure must not invalidate a live response.
                    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try? JSONEncoder().encode(result).write(to: file, options: .atomic)
                }
            }
            for item in result.items {
                seen.insert(item.id)
                rows.append(item.row)
            }
            await progress(Double(rows.count) / Double(total))
        }
        try Task.checkCancellation()
        guard rows.count == total else { throw WordFeed.invalid }
        return rows
    }
}
