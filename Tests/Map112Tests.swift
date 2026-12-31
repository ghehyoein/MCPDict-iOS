import XCTest
@testable import MCPDictIOS

final class Map112Tests: XCTestCase {
    func testPinchSuppressesBothFingerReleasesButNotNextTap() {
        var sequence = MapTouchSequence()
        sequence.begin(1)
        XCTAssertFalse(sequence.suppressTap)
        sequence.begin(1)
        XCTAssertTrue(sequence.suppressTap)
        XCTAssertFalse(sequence.end(1))
        XCTAssertTrue(sequence.suppressTap)
        XCTAssertTrue(sequence.end(1))
        XCTAssertTrue(sequence.suppressTap)
        sequence.begin(1)
        XCTAssertTrue(sequence.end(1))
        XCTAssertFalse(sequence.suppressTap)
        sequence.begin(2)
        XCTAssertTrue(sequence.suppressTap)
        sequence.cancel()
        XCTAssertTrue(sequence.suppressTap)
        sequence.begin(1)
        XCTAssertFalse(sequence.suppressTap)
    }

    private let table = TablePackage(
        id: "甲", name: "甲", fullName: "甲", atlas: [], dictionary: [], administrative: [],
        source: "", sourceCommit: "", recordCount: 0, size: 0, sha256: "", url: ToneDisplay.previewTable.url,
        metadata: ["聲調": #"{"1":["31","1","1","陰平",""],"2a":["24","2","1","陽平",""]}"#],
        location: TableLocation(longitude: 120, latitude: 28))

    func testHomophoneLabelsAndCopyTextKeepIndependentFirstSeenOrder() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋)")
        _ = try db.rows("""
            INSERT INTO langs VALUES ('中 忠','甲','pa1-','一'), ('忠 中','甲','pa1-','一'),
                                     ('忠','甲','pa1-','二'), ('忠','甲','pa2','三'),
                                     ('中','甲','pa3-','四'), ('忠','甲','pa1-','二')
            """)
        let repository = DictionaryRepository()
        try await repository.open(url)
        let result = try await repository.mapSearch("pa", mode: .pronunciation, names: ["甲"])
        let group = try XCTUnwrap(result.groups[""])
        let lines = try XCTUnwrap(group["甲"])
        XCTAssertEqual(lines.map(\.text), ["中", "忠", "忠", "忠", "中"])
        XCTAssertEqual(lines.map(\.note), ["一", "一", "二", "三", "四"])
        let projection = MapProjection(group: group, mode: .pronunciation, tableByName: ["甲": table],
                                       colorGrouping: .atlas, colors: [:], toneStyle: "hidden", pitchStyle: "hidden")
        let point = try XCTUnwrap(projection.project(["甲"]).first)
        let marker = ReadingMarkers.note("", pronunciation: "pa1-")
        XCTAssertEqual(point.reading, "中  \(marker) / 忠  \(marker) / 忠")
        XCTAssertEqual(point.copyText, "pa1- / pa2 / pa3-")
    }

    func testExpandedDetailsKeepDistinctNotesAndToneKeyOrder() {
        func line(_ value: String, _ note: String) -> MapSearchResult.Line {
            .init(text: value, pronunciation: value, note: note)
        }
        let source = [line("pa1/pa2a", "原註"), line("pa1", "原註"), line("pa1", "另註")]
        for mode in [SearchMode.character, .note] {
            let context = MapReadingContext(table: table, character: "中", lines: source, comparing: nil, mode: mode)
            XCTAssertEqual(context.lines, [line("pa1", "原註"), line("pa2a", "原註"), line("pa1", "另註")])
            XCTAssertEqual(context.reading(at: 1).characters, "中")
            XCTAssertEqual(context.toneLabels(for: "pa2a pa9 pa1 pa2a"), "陽平 · 陰平 · 陽平")
        }
    }

    func testCancelledSearchThrowsEvenWithEmptyScope() async throws {
        let repository = DictionaryRepository()
        let search = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await repository.mapSearch("中", mode: .character, names: [])
        }
        do { _ = try await search.value; XCTFail("Expected cancellation") } catch is CancellationError {}
    }
}
