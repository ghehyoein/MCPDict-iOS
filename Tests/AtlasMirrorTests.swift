import XCTest
import CryptoKit
@testable import MCPDictIOS

final class AtlasMirrorTests: XCTestCase {
    private let content = Data(#"{"items":[{"id":1,"location_name":"甲","standard_word":"雨","local_expression":"落雨","ipa":"a","notes":"例"}]}"#.utf8)

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func origin(_ data: Data) -> AtlasClient {
        AtlasClient(transport: { url in
            (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
    }

    func testPartialManifestUsesOnlyMatchingPointsAndPreservesLiveProfiles() async throws {
        let hash = digest(content)
        let manifest = Data("""
        {"points":[{"location_name":"甲","latitude":1,"longitude":2,"entry_count":1,"sha256":"\(hash)"},
        {"location_name":"乙","latitude":1,"longitude":2,"entry_count":9,"sha256":"\(hash)"}]}
        """.utf8)
        let live = Data("""
        {"points":[{"location_name":"甲","latitude":1,"longitude":2,"entry_count":1,"description":"新"},
        {"location_name":"乙","latitude":1,"longitude":2,"entry_count":10},
        {"location_name":"丙","latitude":1,"longitude":2,"entry_count":5}]}
        """.utf8)
        let tables = try await WordFeed.atlasCatalog(client: origin(live), mirror: { url in
            XCTAssertEqual(url.absoluteString, "https://raw.githubusercontent.com/ghehyoein/Chinese-Dialect-Atlas-Release/main/vocabulary/map-points.json")
            return manifest
        })
        XCTAssertEqual(tables.map(\.mirrorSHA256), [hash, nil, nil])
        XCTAssertEqual(tables.first?.metadata?["詞表說明"], "新")
        let table = try XCTUnwrap(tables.first)
        let blocked = AtlasClient(transport: { _ in throw URLError(.notConnectedToInternet) })
        let fallback = try await WordFeed.atlasCatalog(client: blocked, mirror: { _ in manifest })
        XCTAssertEqual(Set(fallback.map(\.name)), ["甲", "乙"])
        let result = try await WordFeed.fetch(table, client: blocked, mirror: { [content] url in
            XCTAssertEqual(url.lastPathComponent, hash + ".json")
            return content
        }) { _ in }
        XCTAssertEqual(result.rows, [["落雨", "a", "雨 · 例", ""]])
        XCTAssertEqual(result.table.mirrorSHA256, hash)
        let direct = try await WordFeed.atlasCatalog(client: origin(live), mirror: { _ in throw WordFeed.invalid })
        XCTAssertTrue(direct.allSatisfy { $0.mirrorSHA256 == nil })
        XCTAssertEqual(direct.count, 3)
    }

    func testBadMirrorsFallBackButCancellationStops() async throws {
        let live = Data(#"{"page":1,"items":[{"id":2,"location_name":"甲","standard_word":"乙","local_expression":"丙","ipa":"t"}]}"#.utf8)
        var table = WordTable(source: .atlas, name: "甲", location: nil, area: "", count: 1, mirrorSHA256: digest(content))
        let wrong = Data(String(decoding: content, as: UTF8.self).replacingOccurrences(of: "甲", with: "丁").utf8)
        for hash in [digest(content), digest(wrong)] {
            table.mirrorSHA256 = hash
            let result = try await WordFeed.fetch(table, client: origin(live), mirror: { _ in wrong }) { _ in }
            XCTAssertNil(result.table.mirrorSHA256)
            XCTAssertEqual(result.rows, [["丙", "t", "乙", ""]])
        }
        do {
            _ = try await WordFeed.fetch(table, client: origin(live), mirror: { _ in throw CancellationError() }) { _ in }
            XCTFail("Cancellation must not start the origin download")
        } catch is CancellationError {}
    }
}
