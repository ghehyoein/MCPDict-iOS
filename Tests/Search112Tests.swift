import XCTest
@testable import MCPDictIOS

final class Search112Tests: XCTestCase {
    private func fixture(_ rows: [[String]], layout: String = "字組, 語言, 讀音, 註釋") async throws -> DictionaryRepository {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(\(layout), columnsize=0)")
        try db.batch("INSERT INTO langs(字組, 語言, 讀音, 註釋) VALUES (?,?,?,?)") { insert in
            for row in rows { try insert(row) }
        }
        let repo = DictionaryRepository()
        try await repo.open(url)
        return repo
    }

    func testLongQueryMergesOverlappingRowsBeforePagingInBothLayouts() async throws {
        let middle = (0..<512).compactMap { UnicodeScalar(0x5000 + $0).map(String.init) }
        let query = "中" + middle.joined() + "𰻞 中"
        let selection = (0..<3306).map { "點\($0)" }
        for layout in ["字組, 語言, 讀音, 註釋", "讀音, 語言 UNINDEXED, 註釋, 字組"] {
            let repo = try await fixture([
                ["𰻞", "點0", "a", "一"],
                ["中 忠 𰻞", "點3305", "b", "二"],
                ["中", "未選", "c", "三"],
                [middle[300], "點0", "d", "四"],
                ["中", "點0", "e", "五"]
            ], layout: layout)
            let all = try await repo.searchAllCharacters(query, language: "", languages: selection)
            XCTAssertEqual(all.map(\.id), [1, 2, 4, 5])
            XCTAssertEqual(all.map(\.characters), ["𰻞", "中 𰻞", middle[300], "中"])
            let page = try await repo.search(query, mode: .character, language: "", offset: 1, languages: selection, limit: 2)
            XCTAssertEqual(page, Array(all.dropFirst().prefix(2)))
            let single = try await repo.searchAllCharacters(query, language: "點3305")
            XCTAssertEqual(single.map(\.id), [2])
        }
    }

    func testLongQueryRetainsExactLanguageAfterIndexIntersection() async throws {
        let query = (0..<80).compactMap { UnicodeScalar(0x5000 + $0).map(String.init) }.joined() + "中"
        let names = ["甲-乙", "甲 乙", "甲\"乙", "☆"]
        let repo = try await fixture(names.map { ["中", $0, "a", ""] })
        for name in names {
            let rows = try await repo.searchAllCharacters(query, language: "", languages: [name])
            XCTAssertEqual(rows.map(\.language), [name])
        }
    }

    func testFoldedFTSCandidatesDoNotConsumePagesOrCountAsHits() async throws {
        let repo = try await fixture([
            ["a", "甲", "a", ""], ["A", "乙", "b", ""],
            ["a 中", "甲", "c", ""], ["A a", "丙", "d", ""]
        ])
        let first = try await repo.search("A", mode: .character, language: "", limit: 1)
        let next = try await repo.search("U+0041", mode: .character, language: "", offset: 1, limit: 1)
        XCTAssertEqual(first.map(\.id), [2])
        XCTAssertEqual(next.map(\.id), [4])
        let prepared = try await PreparedDictionarySearch.run(("A", .character, "", ["甲", "乙", "丙"]),
                                                              tables: [], range: .all, repository: repo, previous: [])
        XCTAssertEqual(prepared.rows, first + next)
        XCTAssertEqual(prepared.rows.map(\.characters), ["A", "A"])
        XCTAssertEqual(prepared.coverage?.all.missing, ["甲"])
        XCTAssertEqual(prepared.groups["A"]?.map(\.language), ["乙", "丙"])
    }

    func testSplitIPAMatchesCanonicalSpellingsWithoutDroppingDiacritics() async throws {
        let repo = try await fixture([
            ["甲", "乙", "ka\u{303}1/ki2", ""],
            ["乙", "乙", "ku2/a\u{303}3", ""],
            ["丙", "乙", "ka\u{303}4/kã5", ""]
        ])
        for (input, expected) in [
            ("a", ["a\u{303}3", "ka\u{303}1", "ka\u{303}4"]),
            ("\u{303}", ["ka\u{303}1", "a\u{303}3", "ka\u{303}4"]),
            ("ã", ["a\u{303}3", "ka\u{303}1", "ka\u{303}4", "kã5"]),
            ("a\u{303}", ["a\u{303}3", "ka\u{303}1", "ka\u{303}4", "kã5"])
        ] {
            let result = try await PreparedDictionarySearch.run((input, .pronunciation, "", nil),
                tables: [], range: .all, repository: repo, previous: [])
            XCTAssertEqual(result.rows.map(\.pronunciation), expected)
        }
    }

    func testHistoricalNotesInReadingAndCommentAreSearchableTogether() async throws {
        let name = "鄭張上古"
        let repo = try await fixture([
            ["手", name, "hljuʔ〚書九{切}手{聲}幽2〛", "手足"],
            ["守", name, "hljuʔ〚書九{切}守{聲}幽2〛", ""],
            ["來", "白－沙上古", "mə．rˤək (dialect)", "來到"],
            ["甲", "其他", "a (dialect)", "ma\u{306}"],
            ["乙", "其他", "hljuʔ", "幽2"]
        ])
        for input in ["手足 書九", "幽2 足", Array(repeating: "手足 幽2", count: 33).joined(separator: " ")] {
            let result = try await PreparedDictionarySearch.run((input, .note, "", [name]),
                tables: [], range: .all, repository: repo, previous: [])
            XCTAssertEqual(result.rows.map(\.characters), ["手"])
            let map = try await repo.mapSearch(input, mode: .note, names: [name])
            XCTAssertEqual(map.choices, ["手"])
            XCTAssertEqual(map.groups["手"]?[name]?.first?.note, "手足")
        }
        for (offset, character) in ["手", "守"].enumerated() {
            let page = try await repo.search("書九", mode: .note, language: name, offset: offset, limit: 1)
            XCTAssertEqual(page.map(\.characters), [character])
        }
        for (term, expected) in [("dialect", ["來"]), ("mă", ["甲"]), ("hljuʔ", [])] {
            let rows = try await repo.search(term, mode: .note, language: "")
            XCTAssertEqual(rows.map(\.characters), expected)
        }
    }

    func testSelectedSchemesFilterBeforePagingButTextDescriptionsRemainSearchable() async throws {
        let defaults = UserDefaults.standard
        let key = ReadingFormatPreferences.key
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        var prefs = ReadingFormatPreferences()
        prefs.values["zyyy_display"] = ["1"]
        prefs.values["mc_display"] = ["0"]
        defaults.set(prefs.encoded, forKey: key)
        let name = "中原音韻"
        let mc = (["thomh", "thomH"] + Array(repeating: "other", count: 16)
            + ["透開一覃去", "咸攝", "咸開一去勘透", "去聲53勘", "去声28勘", "他紺切"]).joined(separator: "/")
        let repo = try await fixture([
            ["甲", name, "pa1/ki1/ku1/ko1/ke1", "注"],
            ["乙", name, "ka1/spa1/ku1/ko1/ke1", ""],
            ["丙", name, "**ka1/pa1/ku1/ko1/ke1**", ""],
            ["㐁", "廣韻", mc, "無光又舌出皃又吐念切"],
            ["㔃", "西儒耳目資", "tsyɛʔ7", "çiu\u{65}\u{306}"]
        ])
        for (offset, expected) in ["丙", "乙"].enumerated() {
            let page = try await repo.search("pa", mode: .pronunciation, language: name, offset: offset, limit: 1)
            XCTAssertEqual(page.map(\.characters), [expected])
        }
        let map = try await repo.mapSearch("pa", mode: .pronunciation, names: [name])
        XCTAssertEqual(map.groups[""]?[name]?.map(\.text), ["丙", "乙"])
        let hidden = try await repo.search("other", mode: .pronunciation, language: "廣韻")
        XCTAssertTrue(hidden.isEmpty)
        for mode in [SearchMode.note, .pronunciation] {
            for input in ["開一去", "他紺", "透開一", "去声28"] {
                let rows = try await repo.search(input, mode: mode, language: "廣韻")
                XCTAssertEqual(rows.map(\.characters), ["㐁"])
                let map = try await repo.mapSearch(input, mode: mode, names: ["廣韻"])
                XCTAssertEqual(map.groups[mode == .note ? "㐁" : ""]?["廣韻"]?.first?.pronunciation, mc)
            }
        }
        for (term, expected) in [("開一去 舌", ["㐁"]), ("thomh", []), ("çiuĕ", ["㔃"])] {
            let result = try await repo.search(term, mode: .note, language: "")
            XCTAssertEqual(result.map(\.characters), expected)
        }
        prefs.values["zyyy_display"] = ["0"]
        defaults.set(prefs.encoded, forKey: key)
        let changed = try await repo.search("pa", mode: .pronunciation, language: name)
        XCTAssertEqual(changed.map(\.characters), ["甲"])
    }

    func testHistoricalReverseLookupSkipsSharedAnnotationButNotToneOrOtherSyllables() async throws {
        let name = "鄭張上古"
        let repo = try await fixture([
            ["事", name, "zrɯs/zrɯʔ〚鉏吏{切}史{聲}之〛", "原注"],
            ["甲", name, "azrɯs", ""], ["乙", name, "zrɯs〚別注〛", ""],
            ["乞", "白－沙上古", "C．qʰət", ""], ["丙", "其他", "C．qʰət", ""]
        ])
        let key = DictionaryPronunciations.homophoneKey("zrɯs〚鉏吏{切}史{聲}之〛", language: name)
        XCTAssertEqual(key, "zrɯs")
        let exact = try await PreparedDictionarySearch.run((key, .pronunciation, "", [name]),
            tables: [], range: .all, repository: repo, previous: [], homophonesOnly: true)
        XCTAssertEqual(exact.rows.map(\.characters), ["事", "乙"])
        XCTAssertEqual(exact.rows.first?.note, "原注")
        XCTAssertEqual(exact.rows.first?.pronunciation, "zrɯs〚鉏吏{切}史{聲}之〛")
        let partial = try await repo.search(key, mode: .pronunciation, language: name)
        XCTAssertEqual(partial.map(\.characters), ["事", "乙", "甲"])
        let aliases = try await repo.search("*C.qʰət", mode: .pronunciation, language: "")
        XCTAssertEqual(aliases.map(\.characters), ["乞"])
    }

    func testNotesMatchInsideWordsInDictionaryAndMap() async throws {
        let name = "蘇州東村"
        let source = [
            ["崗", name, "kɑ̃1", "站~;花~岩"],
            ["徛", name, "dʑi4", "~桶:供幼儿站立的高木桶;~稻:站立的稻子"],
            ["立", name, "lieʔ8", "站;~春/~夏/~秋/~冬"],
            ["站", name, "dzɛ4", "~头:车站"],
            ["糧", name, "liã2", "~站"]
        ]
        let repo = try await fixture(source + [["站", name, "dzɛ4", "無"], ["甲", "其他", "x", "車站"]])
        for size in [1, 64, 65, 316] {
            let scope = [name] + (1..<size).map { "點\($0)" }
            let query = try await PreparedDictionarySearch.run(("站", .note, "", scope),
                tables: [], range: .all, repository: repo, previous: [])
            XCTAssertEqual(query.rows.map(\.note), source.map { $0[3] })
            XCTAssertEqual(query.coverage?.matches(for: query.groups["徛"] ?? []).count, 1)
            let map = try await repo.mapSearch("站", mode: .note, names: Set(scope))
            XCTAssertEqual(map.choices, source.map { $0[0] })
            for row in source {
                XCTAssertEqual(map.groups[row[0]]?[name]?.map(\.note), [row[3]])
            }
        }
        for term in ["站立", "幼儿站", "木桶 站", "稻  供", "站立的高木桶;~稻"] {
            let rows = try await repo.search(term, mode: .note, language: name)
            XCTAssertEqual(rows.map(\.characters), ["徛"], term)
        }
    }

    func testLiteralNotesAndUnindexedLanguageFallback() async throws {
        let repo = try await fixture([
            ["甲", "吳", "ɡe", "a%_b\t𰻞\" OR 沒有"],
            ["乙", "吳", "de", "a12b"],
            ["丙", "外", "ge", "a%_b"]
        ], layout: "語言 UNINDEXED, 字組, 讀音, 註釋")
        for term in ["%_", "𰻞\"", " \" OR ", Array(repeating: "%_", count: 66).joined(separator: " ")] {
            let rows = try await repo.search(term, mode: .note, language: "吳")
            XCTAssertEqual(rows.map(\.characters), ["甲"])
        }
        for term in ["", "  ", "x\" OR \"a", "\0", "𰻞不存在"] {
            let rows = try await repo.search(term, mode: .note, language: "")
            XCTAssertTrue(rows.isEmpty)
        }
        let sounds = try await repo.search("ge", mode: .pronunciation, language: "吳")
        XCTAssertEqual(sounds.map(\.characters), ["甲"])
    }

    func testKeyboardAndIPAGAgreeForPagingSplittingAndMap() async throws {
        let name = "吳"
        let repo = try await fixture([
            ["甲", name, "aɡe1", ""], ["乙", name, "ɡe2", ""], ["丙", name, "ge3", ""],
            ["丁", name, "de/ɡe4", ""], ["戊", name, "gɡe5", ""], ["己", "外", "ge6", ""],
            ["庚", name, "ŋe", ""], ["辛", name, "ɡ̊e", ""]
        ])
        for term in ["ge", "ɡe"] {
            let all = try await repo.searchAll(term, mode: .pronunciation, language: name, languages: nil)
            XCTAssertEqual(all.map(\.characters), ["乙", "丙", "甲", "丁", "戊"])
            let page = try await repo.search(term, mode: .pronunciation, language: name, offset: 1, limit: 2)
            XCTAssertEqual(page, Array(all[1...2]))
            let result = try await PreparedDictionarySearch.run((term, .pronunciation, "", [name]),
                tables: [], range: .all, repository: repo, previous: [])
            let expected = ["ɡe2", "ge3", "ɡe4", "aɡe1", "gɡe5"]
            XCTAssertEqual(result.rows.map(\.pronunciation), expected)
            let map = try await repo.mapSearch(term, mode: .pronunciation, names: [name])
            XCTAssertEqual(map.groups[""]?[name]?.map(\.pronunciation), expected)
        }
        for term in ["g", "ɡ"] {
            let rows = try await repo.searchAll(term, mode: .pronunciation, language: name, languages: nil)
            XCTAssertEqual(rows.map(\.characters), ["乙", "丙", "戊", "辛", "甲", "丁"])
        }
        for term in ["gge", "ɡɡe", "ɡge"] {
            let rows = try await repo.search(term, mode: .pronunciation, language: name)
            XCTAssertEqual(rows.map(\.pronunciation), ["gɡe5"])
        }
    }

    func testEquivalentIdeographsKeepBothIndexedSpellings() async throws {
        let repo = try await fixture([["\u{F900}", "甲", "a", ""], ["\u{8C48}", "乙", "b", ""]])
        let rows = try await repo.searchAllCharacters("\u{F900}\u{8C48}", language: "")
        XCTAssertEqual(rows.map(\.id), [1, 2])
    }

    func testWhitespaceAndNullCodePointsDoNotProduceMalformedMatch() async throws {
        let repo = try await fixture([["中", "甲", "a", ""]])
        for input in ["U+0020", "u+0000", "\0"] {
            let found = try await repo.searchAllCharacters(input, language: "")
            XCTAssertTrue(found.isEmpty)
        }
        let repeated = try await repo.searchAllCharacters(String(repeating: "中 \n", count: 2_000), language: "")
        XCTAssertEqual(repeated.map(\.id), [1])
    }

    func testUnknownHeadwordLiteralAndUnicodeLists() async throws {
        let repo = try await fixture([
            ["□", "甲", "a", ""], ["中 □", "甲", "b", ""],
            ["忠", "甲", "c", "□"], ["𠀀", "乙", "d", ""], ["□", "乙", "e", ""]
        ])
        for input in ["□", "U+25A1"] {
            let rows = try await repo.searchAllCharacters(input, language: "甲")
            XCTAssertEqual(rows.map(\.characters), ["□", "□"])
            let map = try await repo.mapSearch(input, mode: .character, names: ["甲"])
            XCTAssertEqual(map.groups["□"]?["甲"]?.map(\.pronunciation), ["a", "b"])
        }
        let mixed = "中 U+25A1 u+20000 U+4E2D"
        XCTAssertEqual(CharacterResults.characters(mixed), ["中", "□", "𠀀"])
        let rows = try await repo.searchAllCharacters(mixed, language: "")
        XCTAssertEqual(rows.map(\.characters), ["□", "中 □", "𠀀", "□"])
        let page = try await repo.search(mixed, mode: .character, language: "", offset: 1, limit: 2)
        XCTAssertEqual(page, Array(rows[1...2]))
        XCTAssertEqual(CharacterResults.characters("U+D800 U+110000 U+0000 U+XYZ"), [])
        let long = try await repo.searchAllCharacters("□中甲乙丙丁戊己庚辛", language: "甲")
        XCTAssertEqual(long.map(\.characters), ["□", "中 □"])
    }

    func testRaisedDigitsAndCombiningMarksKeepOnlyMatchingForms() async throws {
        let repo = try await fixture([
            ["甲", "吳", "aɡe⁵⁵", ""], ["乙", "吳", "ge55", ""],
            ["丙", "吳", "ti/ɡe5⁵", ""], ["丁", "吳", "kã1/kã1/ki2", ""]
        ])
        for input in ["ge55", "ɡe⁵⁵", "ɡe5⁵"] {
            let rows = try await repo.searchAll(input, mode: .pronunciation, language: "", languages: nil)
            XCTAssertEqual(rows.map(\.characters), ["乙", "甲", "丙"])
            let page = try await repo.search(input, mode: .pronunciation, language: "", limit: 1)
            XCTAssertEqual(page, Array(rows.prefix(1)))
            let map = try await repo.mapSearch(input, mode: .pronunciation, names: ["吳"])
            XCTAssertEqual(map.groups[""]?["吳"]?.map(\.pronunciation), ["ge55", "ɡe5⁵", "aɡe⁵⁵"])
        }
        for term in ["ka\u{303}1", "kã1"] {
            let result = try await PreparedDictionarySearch.run((term, .pronunciation, "", nil),
                tables: [], range: .all, repository: repo, previous: [])
            XCTAssertEqual(result.rows.map { Data($0.pronunciation.utf8) }, [Data(term.utf8)])
        }
        let tools = try await fixture([["甲", "吳", "a", ""], ["乙", "外", "b", ""]],
                                      layout: "字組, 語言 UNINDEXED, 讀音, 註釋")
        let local = try await tools.toolLanguageRows("吳")
        XCTAssertEqual(local.map(\.characters), ["甲"])
        let stats = try await tools.tableStatistics("吳")
        XCTAssertEqual(stats["字數"], "1")
    }
}
