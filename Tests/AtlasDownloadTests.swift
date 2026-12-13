import XCTest
@testable import MCPDictIOS

private actor AtlasStub {
    var calls = [Int]()
    var sleeps = [TimeInterval]()
    let count: Int
    let limitedPage: Int?
    let code: Int
    let repeats: Int
    let generation: Int
    let duplicate: Bool
    let retry: String
    init(count: Int = 601, limitedPage: Int? = nil, code: Int = 429, repeats: Int = 1,
         generation: Int = 0, duplicate: Bool = false, retry: String = "11") {
        self.count = count
        self.limitedPage = limitedPage
        self.code = code
        self.repeats = repeats
        self.generation = generation
        self.duplicate = duplicate
        self.retry = retry
    }

    nonisolated func client() -> AtlasClient {
        AtlasClient(transport: { try await self.send($0) }, sleep: { await self.slept($0) })
    }
    private func slept(_ seconds: TimeInterval) { sleeps.append(seconds) }

    private func send(_ url: URL) throws -> (Data, URLResponse) {
        let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let name = try XCTUnwrap(params.first { $0.name == "locations" }?.value)
        let page = try XCTUnwrap(Int(params.first { $0.name == "page" }?.value ?? ""))
        calls.append(page)
        if limitedPage == page, calls.filter({ $0 == page }).count <= repeats {
            return (Data(), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                headerFields: ["Retry-After": retry, "X-RateLimit-Remaining": "0"])!)
        }
        let start = (page - 1) * 200
        var items = [[String: Any]]()
        for offset in start..<min(start + 200, count) {
            let id = duplicate && offset == 200 ? 0 : offset
            items.append(["id": id + generation, "standard_word": "詞", "local_expression": "詞\(offset)",
                          "ipa": "a\(generation)", "location_name": name])
        }
        let payload: [String: Any] = ["items": items, "page": page, "total": NSNull(), "has_more": start + 200 < count]
        return (try JSONSerialization.data(withJSONObject: payload),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

final class AtlasDownloadTests: XCTestCase {
    private let point = WordTable(source: .atlas, name: "甲", location: nil, area: "", count: 601)
    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testRetrySamePageWithoutDuplicateOrSkippedRows() async throws {
        for code in [429, 403] {
            let stub = AtlasStub(limitedPage: 2, code: code)
            let rows = try await AtlasDownload.fetch(point, client: stub.client(), cache: folder()) { _ in }
            let calls = await stub.calls, sleeps = await stub.sleeps
            XCTAssertEqual(calls, [1,2,2,3,4])
            XCTAssertTrue(sleeps.contains { $0 > 10 && $0 <= 11 })
            XCTAssertEqual(rows.map { $0[0] }, (0..<601).map { "詞\($0)" })
        }
    }

    func testInterruptionThenRestartOrChangedEdition() async throws {
        for change in [0, 1000] {
            let cache = folder()
            let blocked = AtlasStub(limitedPage: 3, repeats: 10)
            do {
                _ = try await AtlasDownload.fetch(point, client: blocked.client(), cache: cache) { _ in }
                XCTFail("Failed pages must not be installed")
            } catch let error as AtlasClient.RateLimit {
                XCTAssertFalse(error.localizedDescription.contains("GitHub"))
                XCTAssertTrue(error.localizedDescription.contains("429"))
            }
            let restart = AtlasStub(generation: change)
            let rows = try await AtlasDownload.fetch(point, client: restart.client(), cache: cache) { _ in }
            let calls = await restart.calls
            XCTAssertEqual(calls, change == 0 ? [1,3,4] : [1,2,3,4])
            XCTAssertEqual(rows.count, 601)
            XCTAssertTrue(rows.allSatisfy { $0[1] == "a\(change)" })
        }
    }

    func testCancellationDuringCooldownKeepsOldWords() async throws {
        let cache = folder()
        let store = WordStore(url: folder())
        try await store.replace(point, rows: [["保留", "a", "", ""]])
        let stub = AtlasStub(limitedPage: 3)
        let task = Task { [point] in
            let rows = try await AtlasDownload.fetch(point, client: stub.client(), cache: cache, waiting: { until in
                if until != nil { withUnsafeCurrentTask { $0?.cancel() } }
            }) { _ in }
            try await store.replace(point, rows: rows)
        }
        do { try await task.value; XCTFail("Expected cancellation") } catch is CancellationError {}
        let original = try await store.search(WordQuery())
        XCTAssertEqual(original.entries.map(\.head), ["保留"])
        let restart = AtlasStub()
        _ = try await AtlasDownload.fetch(point, client: restart.client(), cache: cache) { _ in }
        let calls = await restart.calls
        XCTAssertEqual(calls, [1,3,4])
    }

    func testDuplicatesAreRejected() async throws {
        let stub = AtlasStub(duplicate: true)
        do {
            _ = try await AtlasDownload.fetch(point, client: stub.client(), cache: folder()) { _ in }
            XCTFail("Duplicate page data")
        } catch is DictionaryFailure {}
    }

    func testLargePointLastAndInterruptedNearEnd() async throws {
        let big = WordTable(source: .atlas, name: "1893福安話", location: nil, area: "", count: 67456)
        let other = WordTable(source: .mcp, name: "甲", location: nil, area: "")
        XCTAssertEqual(AtlasDownload.ordered([big, point, other]), [other, point, big])
        let stub = AtlasStub(count: 67456, limitedPage: 337)
        let rows = try await AtlasDownload.fetch(big, client: stub.client(), cache: folder()) { _ in }
        let calls = await stub.calls
        XCTAssertEqual(calls.suffix(4), [336,337,337,338])
        XCTAssertEqual(rows.count, 67456)
        XCTAssertEqual(rows.last?.first, "詞67455")
    }
}
