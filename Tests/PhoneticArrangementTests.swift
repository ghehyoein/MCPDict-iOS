import XCTest
import UIKit
@testable import MCPDictIOS

final class PhoneticArrangementTests: XCTestCase {
    private func reading(_ sound: String, _ language: String = "南部新派", id: Int64 = 11) -> Reading {
        Reading(id: id, characters: "聚", language: language, pronunciation: sound, note: "原註")
    }

    func testSeparateVariantsAndPreserveStructuredFormats() {
        let row = reading("tɕyu5/tɕy5")
        let forms = DictionaryPronunciations.expanded([row])
        XCTAssertEqual(forms, [reading("tɕyu5"), reading("tɕy5")])
        XCTAssertEqual(DictionaryPronunciations.expanded(forms), forms)
        let marked = reading("tsu1=／tɕy1-、ka1?//ta2*\tpa1;pi2")
        XCTAssertEqual(DictionaryPronunciations.expanded([marked]).map(\.pronunciation),
                       ["tsu1=", "tɕy1-", "ka1?", "ta2*", "pa1", "pi2"])
        for language in ["廣韻", "中原音韻", "中唐", "東干甘肅話"] {
            let fields = reading("a/b/c", language)
            XCTAssertEqual(DictionaryPronunciations.expanded([fields]), [fields])
        }
        for sound in ["ka1 ta2", "ka1(a/b)", "ka1{a/b}", "s－［q］ʷi［n|ŋ］－s", "ka1〚a/b〛", "ǀ7", "~,"] {
            XCTAssertNil(DictionaryPronunciations.alternatives(of: reading(sound)))
        }
        let shared = reading("kuɡ/kluɡ〚居六{切}匊{聲}覺1〛", "鄭張上古")
        XCTAssertEqual(DictionaryPronunciations.expanded([shared]).map(\.pronunciation),
                       ["kuɡ〚居六{切}匊{聲}覺1〛", "kluɡ〚居六{切}匊{聲}覺1〛"])
    }

    func testDictionaryModesGridAndCopyUseTheSameForms() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋)")
        _ = try db.rows("INSERT INTO langs VALUES ('聚','南部新派','tɕyu5/tɕy5','原註'), ('甲','南部新派','aɕy5','')")
        let repository = DictionaryRepository()
        try await repository.open(url)
        let expected = ["tɕyu5", "tɕy5"]
        for (text, mode) in [("聚", SearchMode.character), ("原註", .note)] {
            let prepared = try await PreparedDictionarySearch.run((text, mode, "", nil), tables: [],
                range: .all, repository: repository, previous: [], cachedRanks: [:])
            XCTAssertEqual(prepared.groups["聚"]?.first?.readings.map(\.pronunciation), expected)
            XCTAssertEqual(ResultTableIndex(prepared.rows).cells["南部新派"]?["聚"]?.map(\.pronunciation), expected)
        }
        let sound = try await PreparedDictionarySearch.run(("ɕy5", .pronunciation, "", nil), tables: [],
            range: .all, repository: repository, previous: [], cachedRanks: [:])
        XCTAssertEqual(sound.rows.map(\.pronunciation), ["tɕy5", "aɕy5"])
        let copied = ReadingCopy.render([reading("tɕyu5/tɕy5")], plain: false, references: false,
                                        style: "hidden", pitch: "hidden") { _ in nil }
        XCTAssertEqual(copied.components(separatedBy: "\n").count, 2)
        XCTAssertFalse(copied.contains("/"))
        let prefix = DictionaryPronunciations.expanded([reading("tka1"), reading("pa1/ka2")], pronunciationQuery: "ka")
        XCTAssertEqual(prefix.map(\.pronunciation), ["ka2", "tka1"])
    }

    func testSourceExamplesAndPlaceOrderInBothArrangements() async throws {
        let rows = [
            reading("tɕyu5/tɕy5"), reading("tsɥ5", "舒城萬佛湖"), reading("tsɥ5", "太原上蘭"),
            reading("tsɥ5", "偏關"), reading("tɕɥ5", "太原呼延"), reading("tʃɥ5", "蓬萊"),
            reading("zɥ0", "鄞縣"), reading("uo1"), reading("y1"),
            reading("ha1/ka2"), reading("qa1/fa2"), reading("pa1/tʂa3"), reading("θa1/ça1")
        ]
        let sorter = PhoneticSorter()
        let initials = try await sorter.output(rows, tables: [], key: .init(revision: 1, tables: 1, character: "聚", initial: true))
        XCTAssertEqual(initials.groups.map(\.id.title), ["∅", "p", "f", "θ", "ts", "z", "tʃ", "tʂ", "tɕ", "ç", "k", "q", "h"])
        let ts = try XCTUnwrap(initials.groups.first { $0.id.title == "ts" })
        XCTAssertEqual(initials.items[ts.start..<ts.end].map(\.reading.language), ["舒城萬佛湖", "太原上蘭", "偏關"])
        let finals = try await sorter.output(rows, tables: [], key: .init(revision: 1, tables: 1, character: "聚", initial: false))
        XCTAssertEqual(Set(finals.groups.map(\.id.title)), ["a", "yu", "y", "ɥ", "uo"])
        let glide = try XCTUnwrap(finals.groups.first { $0.id.title == "ɥ" })
        XCTAssertEqual(glide.end - glide.start, 6)
        for output in [initials, finals] {
            XCTAssertEqual(output.items.count, 18)
            XCTAssertEqual(Set(output.items.map(\.id)).count, 18)
            XCTAssertTrue(output.items.allSatisfy { $0.reading.note == "原註" && !$0.reading.pronunciation.contains("/") })
        }
        XCTAssertEqual(InitialPlace.of("t͡sʰ"), .alveolar)
        XCTAssertEqual(InitialPlace.of("t͜ɕʰ"), .alveolopalatal)
        XCTAssertEqual(InitialPlace.of("ᵐb"), .bilabial)
        XCTAssertEqual(InitialPlace.of("t̪"), .dental)
    }

    @MainActor func testCrowdedNativeIndexStartsWithZeroInitialAndTargetsItsGroup() async throws {
        let rows = (0..<80).map { reading("t" + String(repeating: "s", count: $0) + "a1") } + [reading("y1")]
        let output = try await PhoneticSorter().output(rows, tables: [],
            key: .init(revision: 1, tables: 1, character: "聚", initial: true))
        let table = UITableView()
        let coordinator = PhoneticIndex.Coordinator()
        var target: String?
        coordinator.jump = { target = $0 }
        coordinator.update(output.groups, table: table)
        let titles = try XCTUnwrap(coordinator.sectionIndexTitles(for: table))
        XCTAssertEqual(titles.count, 81)
        XCTAssertEqual(titles.first, "∅")
        XCTAssertEqual(coordinator.tableView(table, sectionForSectionIndexTitle: "∅", at: 0), 0)
        XCTAssertEqual(target, "∅")
    }
}
