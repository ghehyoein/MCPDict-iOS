import XCTest
@testable import MCPDictIOS

final class HomophoneTableTests: XCTestCase {
    func testRepeatedHeadwordTargetsTappedRowInBothOrders() async throws {
        let table = UITestFixtures.catalog.tables[0]
        let note = String(repeating: "原註", count: 80)
        func reading(_ id: Int64, _ sound: String) -> Reading {
            Reading(id: id, characters: "字", language: table.name, pronunciation: sound, note: note)
        }
        let rows = [reading(1, "ka1"), reading(2, "ki1"), reading(3, "pa1"), reading(4, "ka1")]
        let data = try await PhoneticSorter().homophones(rows, table: table, target: rows.last)
        XCTAssertEqual(data.initials.rows.map(\.label), ["a", "a", "a", "i"])
        XCTAssertEqual(data.finals.rows.map(\.label), ["k", "k", "p", "k"])
        XCTAssertEqual(data.initials.target, PhoneticAnchor(title: "k", offset: 1))
        XCTAssertEqual(data.finals.target, PhoneticAnchor(title: "a", offset: 1))
        for order in [data.initials, data.finals] {
            XCTAssertTrue(order.targetHasLongNote)
            let words = order.rows.flatMap(\.tones).flatMap(\.words)
            XCTAssertEqual(words.map(\.note), rows.map(\.note))
            XCTAssertTrue(words.allSatisfy(\.highlighted))
        }
    }

    func testCancelledHomophonesCannotEmptyCachedDictionaryResults() async throws {
        let sorter = PhoneticSorter()
        let table = UITestFixtures.catalog.tables[0]
        let rows = [Reading(id: 1, characters: "字", language: table.name, pronunciation: "ka1", note: "原註")]
        let byInitial = PhoneticKey(revision: 1, tables: 1, character: "字", initial: true)
        let byFinal = PhoneticKey(revision: 1, tables: 1, character: "字", initial: false)
        _ = try await sorter.output(rows, tables: [table], key: byInitial)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await sorter.homophones(rows, table: table, target: nil)
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled table load completed")
        } catch is CancellationError {}
        let result = try await sorter.output(rows, tables: [table], key: byFinal)
        XCTAssertEqual(result.items.map(\.reading), rows)
        XCTAssertEqual(result.groups.map(\.id.title), ["a"])
        _ = try await sorter.homophones([], table: table, target: nil)
        let cached = await sorter.analyzedCount
        XCTAssertEqual(cached, 1)
    }

    func testSectionOrderMatchesDictionaryAndHighlightsOnlyHeadwords() async throws {
        var table = UITestFixtures.catalog.tables[0]
        table.metadata = ["聲調": #"{"1":["53","1","1","平",""],"2":["34","2","1","平",""]}"#]
        func reading(_ label: String, _ sound: String, _ note: String = "") -> Reading {
            Reading(id: 0, characters: label, language: table.name, pronunciation: sound, note: note)
        }
        let rows = [reading("樂 乐", "ka2/pa1-", "手"), reading("閣", "ka1"), reading("格", "ka10"),
                    reading("阿", "a1"), reading("𰻞", "tsɥ5"), reading("力", "li7", "樂"), reading("□", "~")]
        let sorter = PhoneticSorter()
        let data = try await sorter.homophones(rows, table: table, target: reading("樂", "ka2", "手"))
        for initial in [false, true] {
            let dictionary = try await sorter.output(rows, tables: [table],
                key: .init(revision: 1, tables: 1, character: "", initial: initial))
            let order = initial ? data.initials : data.finals
            XCTAssertEqual(order.groups.map(\.id), dictionary.groups.map(\.id))
            let anchor = try XCTUnwrap(order.target)
            XCTAssertEqual(anchor.title, initial ? "k" : "a")
            let row = try XCTUnwrap(order.rows.first { $0.id == anchor })
            XCTAssertEqual(row.label, initial ? "a" : "k")
            XCTAssertEqual(row.tones.map(\.code), ["1", "2", "10"])
            XCTAssertEqual(row.tones[1].words.map(\.text), ["樂", "乐"])
            let words = order.rows.flatMap(\.tones).flatMap(\.words)
            XCTAssertEqual(words.filter(\.highlighted).map(\.text), ["樂", "樂"])
            XCTAssertTrue(words.contains { $0.text == "𰻞" })
            XCTAssertTrue(order.rows.contains { $0.label == "~" && $0.tones.first?.words.first?.text == "□" })
            XCTAssertTrue(words.contains { $0.note == "樂" && !$0.highlighted })
            XCTAssertEqual(Set(order.rows.map(\.id)).count, order.rows.count)
        }
    }

    func testLargeBundledTableKeepsAllCharactersAndBuildsBothOrders() async throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("BundledTables")
        let catalog = try JSONDecoder().decode(TableCatalog.self, from: Data(contentsOf: root.appendingPathComponent("catalog.json")))
        let table = try XCTUnwrap(catalog.tables.first { $0.name == "普通話" })
        let repo = DictionaryRepository()
        try await repo.open(root.appendingPathComponent("bundled.db"))
        let rows = try await repo.toolLanguageRows(table.name)
        XCTAssertFalse(rows.isEmpty)
        let target = try XCTUnwrap(rows.last)
        let data = try await PhoneticSorter().homophones(rows, table: table, target: target)
        for order in [data.initials, data.finals] {
            let hit = try XCTUnwrap(order.target)
            let row = try XCTUnwrap(order.rows.first { $0.id == hit })
            XCTAssertTrue(row.tones.contains { $0.words.contains(where: \.highlighted) })
            let count = order.rows.reduce(0) { total, row in
                total + row.tones.reduce(0) { $0 + $1.words.count }
            }
            XCTAssertGreaterThanOrEqual(count, rows.count)
            print("HOMOPHONES source=\(rows.count) words=\(count) sections=\(order.groups.count)")
        }
    }

    func testLongNotesDoNotHideTargetAndEmptyDataHasNoAnchor() async throws {
        let table = UITestFixtures.catalog.tables[0]
        let rows = (0..<120).map {
            Reading(id: Int64($0), characters: "□", language: table.name,
                    pronunciation: "tʰi1", note: "第\($0)條原註")
        }
        let sorter = PhoneticSorter()
        let result = try await sorter.homophones(rows, table: table, target: rows.last)
        let order = result.finals
        XCTAssertEqual(order.target, order.rows.last?.id)
        XCTAssertGreaterThan(order.rows.count, 1)
        XCTAssertEqual(order.rows.flatMap(\.tones).flatMap(\.words).map(\.note), rows.map(\.note))
        let long = Reading(id: 122, characters: "長", language: table.name,
                           pronunciation: "tʰi1", note: String(repeating: "長註", count: 400))
        let withLong = try await sorter.homophones(rows + [long], table: table, target: long)
        XCTAssertTrue(withLong.finals.targetHasLongNote)
        XCTAssertEqual(withLong.finals.rows.last?.tones.first?.words.first?.note, long.note)
        let empty = try await sorter.homophones([], table: table, target: nil)
        XCTAssertTrue(empty.initials.groups.isEmpty)
        XCTAssertNil(empty.finals.target)
    }
}
