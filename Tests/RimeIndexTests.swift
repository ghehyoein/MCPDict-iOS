import XCTest
import UIKit
@testable import MCPDictIOS

final class RimeIndexTests: XCTestCase {
    func testRimeCategories() {
        XCTAssertEqual(RimeCategory.allCases, [.historical, .regional, .ancient])
        XCTAssertEqual(RimeCategory.historical.books, ["廣韻", "集韻", "平水韻", "蒙古字韻", "中原音韻", "西儒耳目資"])
        XCTAssertEqual(RimeCategory.regional.books, ["分韻撮要", "荆音韻彙", "蘇州評彈音韻"])
        XCTAssertEqual(RimeCategory.ancient.books, ["王力", "李方桂", "鄭張尚芳", "古音匯纂"])
        XCTAssertNil(Bundle.main.url(forResource: "rimes-切韻正心", withExtension: "json", subdirectory: "BundledTables"))
    }

    func testBundledSourcesAndReverseIndex() throws {
        let counts = ["集韻": 61, "平水韻": 31, "蒙古字韻": 15,
                      "中原音韻": 19, "西儒耳目資": 50, "分韻撮要": 52, "荆音韻彙": 24,
                      "蘇州評彈音韻": 20, "王力": 30, "李方桂": 23, "鄭張尚芳": 49, "古音匯纂": 33]
        for (name, count) in counts {
            let index = try RimeIndex(book: name)
            XCTAssertEqual(index.headings.count, count, name)
            for (i, heading) in index.headings.enumerated() {
                XCTAssertFalse(heading.name.isEmpty)
                for section in heading.sections {
                    XCTAssertFalse(section.characters.isEmpty)
                    XCTAssertEqual(Set(section.characters.map { Data($0.utf8) }).count, section.characters.count)
                    for character in section.characters {
                        XCTAssertTrue(index.matches(character).contains(i))
                    }
                }
            }
            XCTAssertTrue(index.matches("not a character").isEmpty)
        }
    }
    func testNoInferredRhymesAndMultipleReadings() throws {
        for name in ["王力", "李方桂", "鄭張尚芳", "古音匯纂"] {
            let index = try RimeIndex(book: name)
            XCTAssertTrue(index.matches("東").map { index.headings[$0].name }.contains("東"), name)
        }
        let compilation = try RimeIndex(book: "古音匯纂")
        XCTAssertEqual(compilation.matches("上").map { compilation.headings[$0].name }, ["陽"])
        XCTAssertEqual(Set(compilation.matches("个").map { compilation.headings[$0].name }), ["歌", "元"])
        let western = try RimeIndex(book: "西儒耳目資")
        let headwords = western.headings[2].sections.flatMap(\.characters).map { Data($0.utf8) }
        XCTAssertTrue(headwords.contains(Data("黹".utf8)))
        XCTAssertTrue(headwords.contains(Data("黹".utf8)))
        let index = try RimeIndex(book: "平水韻")
        XCTAssertEqual(index.matches("東").map { index.headings[$0].name }, ["東"])
        XCTAssertGreaterThan(index.matches("行").count, 1)
    }
}

extension RimeIndexTests {
    func testAllBooksHaveNavigableGroupsAndPairedAnnotations() throws {
        for book in RimeCategory.allCases.flatMap(\.books) {
            let index = try RimeIndex(book: book)
            XCTAssertEqual(index.directory.flatMap(\.indices), Array(index.headings.indices), book)
            for i in index.headings.indices {
                let locations = index.locations(i)
                XCTAssertFalse(locations.isEmpty)
                for location in locations {
                    let entry = index[location]
                    XCTAssertFalse(entry.head.isEmpty)
                    XCTAssertTrue(entry.notes.isEmpty || entry.notes.count == entry.characters.count)
                    for word in entry.characters {
                        XCTAssertTrue(index.readings(word).contains(location), book + word)
                    }
                }
            }
        }
    }

    func testRareHeadwordUsesBundledGlyph() throws {
        let word = "𥎰"
        let index = try RimeIndex(book: "廣韻")
        let location = try XCTUnwrap(index.readings(word).first)
        XCTAssertEqual(index[location].head, word)
        let value = GlyphStandard.attributed(word, font: .systemFont(ofSize: 22), standard: .system)
        XCTAssertEqual(value.string, word)
        let font = try XCTUnwrap(value.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(font.fontName, "PlangothicP1")
    }

    func testGuangyunDirectoryInitialFilterAndPolyphonicReverseLookup() throws {
        let index = try RimeIndex(book: "廣韻")
        XCTAssertEqual(index.directory.count, 16)
        XCTAssertEqual(index.headings.count, 58)
        XCTAssertEqual(index.headings.indices.reduce(0) { $0 + index.locations($1).count }, 3884)
        let dong = try XCTUnwrap(index.readings("東").first)
        XCTAssertEqual(index.path(dong.heading), "通攝 · 東")
        let stops = index.locations(dong.heading, initial: "端")
        XCTAssertEqual(stops.map { index[$0].head }, ["東", "董", "涷", "豰"])
        XCTAssertEqual(stops.map { index[$0].caption }, ["德紅切", "多動切", "多貢切", "丁木切"])
        XCTAssertTrue(index[dong].notes.first?.hasPrefix("春方也") == true)
        let same = index.locations(dong.heading, initial: "見").filter { $0.section == 0 }
        XCTAssertTrue(Set(same.map { index[$0].head }).isSuperset(of: ["弓", "公"]))
        XCTAssertGreaterThan(index.readings("行").count, 1)
        XCTAssertTrue(index.readings("凇").contains { index[$0].characters.contains("淞〈凇〉") })
        let reading = try XCTUnwrap(index[dong].guangyun)
        XCTAssertEqual(index.matching(reading, fields: [.she, .rhyme, .initial]), stops)
    }

    func testOtherBookDetailsUseSourceGroups() throws {
        let ji = try RimeIndex(book: "集韻")
        let dong = try XCTUnwrap(ji.readings("東").first)
        XCTAssertEqual(ji[dong].caption, "都籠切")
        XCTAssertTrue(ji[dong].notes.first?.contains("許慎說文") == true)
        let regional = try RimeIndex(book: "分韻撮要")
        let first = try XCTUnwrap(regional.readings("先").first)
        XCTAssertEqual(regional[first].initial, "心")
        XCTAssertEqual(regional[first].notes.first, "前進又始也早也")
        let ancient = try RimeIndex(book: "王力")
        let old = try XCTUnwrap(ancient.readings("東").first)
        XCTAssertEqual(ancient[old].initial, "t")
        XCTAssertEqual(ancient[old].caption, "ɔŋ")
        let suzhou = try RimeIndex(book: "蘇州評彈音韻")
        let su = try XCTUnwrap(suzhou.readings("栋").first)
        XCTAssertEqual(suzhou[su].notes, ["", "(树名，阴去异)"])
    }
}

extension RimeIndexTests {
    func testBatchLookupKeepsOrderPolyphonyAndMissingWords() throws {
        let index = try RimeIndex(book: "廣韻")
        let results = try index.lookup("東、行 東\n𥎰，🧭")
        XCTAssertEqual(results.map(\.word), ["東", "行", "𥎰", "🧭"])
        XCTAssertEqual(results[1].matches, index.readings("行"))
        XCTAssertGreaterThan(results[1].matches.count, 1)
        XCTAssertFalse(results[2].matches.isEmpty)
        XCTAssertTrue(results[3].matches.isEmpty)
        let western = try RimeIndex(book: "西儒耳目資")
        let words = try western.lookup("黹黹")
        XCTAssertEqual(words.count, 2)
        XCTAssertTrue(words.allSatisfy { !$0.matches.isEmpty })
    }

    func testMultiAxisFilterAndStableGrouping() throws {
        let index = try RimeIndex(book: "廣韻")
        let all = index.headings.indices.flatMap { index.locations($0) }
        var options = RimeOptions()
        XCTAssertEqual(index.arranged(all, options: options), all)
        options.toggle("開", for: .openness)
        options.toggle("三A", for: .division)
        options.toggle("三B", for: .division)
        options.toggle("平", for: .tone)
        let expected = all.filter {
            let gy = index[$0].guangyun!
            return gy.openness == "開" && gy.division == "三" && ["A", "B"].contains(gy.subclass) && gy.tone == "平"
        }
        XCTAssertFalse(expected.isEmpty)
        XCTAssertEqual(index.visibleHeadings(options), Set(expected.map(\.heading)))
        func permutations(_ axes: [RimeAxis]) -> [[RimeAxis]] {
            axes.flatMap { first -> [[RimeAxis]] in
                let rest = axes.filter { $0 != first }
                return [[first]] + permutations(rest).map { [first] + $0 }
            }
        }
        let orders = permutations(index.sortableAxes)
        XCTAssertEqual(orders.count, 64)
        for order in orders {
            options.order = order
            let arranged = index.arranged(all, options: options)
            let byClass = ["A", "B"].flatMap { value in expected.filter { index[$0].features.division == "三" + value } }
            if !order.contains(.initial) {
                XCTAssertEqual(arranged, order.contains(.division) ? byClass : expected)
            }
            XCTAssertEqual(Set(arranged), Set(expected))
        }
        options.toggle("平", for: .tone)
        XCTAssertNil(options.filters[.tone])
        for order in orders {
            let rows = index.arranged(all, options: RimeOptions(order: order))
            XCTAssertEqual(rows.count, all.count)
            XCTAssertEqual(Set(rows), Set(all))
            let first = try XCTUnwrap(order.first)
            XCTAssertEqual(GyIndex.ordered(rows.map { index[$0].features[first] }), index.choices[first])
            let ranks = order.map { axis in
                Dictionary(uniqueKeysWithValues: (index.choices[axis] ?? []).enumerated().map { ($1, $0) })
            }
            let keys = rows.map { row in
                order.indices.map { ranks[$0][index[row].features[order[$0]]] ?? -1 }
            }
            XCTAssertFalse(zip(keys, keys.dropFirst()).contains { $1.lexicographicallyPrecedes($0) })
        }
    }

    func testBookSpecificFeatures() throws {
        for name in ["廣韻", "平水韻"] {
            let index = try RimeIndex(book: name)
            XCTAssertEqual(index.choices[.division], ["一", "二", "三", "三A", "三B", "三C", "四"])
            let dong = try XCTUnwrap(index.readings("東").first)
            var expected = RimeFeatures("", "一", "", "平")
            expected.initial = "端"
            XCTAssertEqual(index[dong].features, expected)
        }
        for name in ["荆音韻彙", "中原音韻"] {
            let index = try RimeIndex(book: name)
            XCTAssertEqual(index.choices[.openness], ["開", "齊", "合", "撮"])
            XCTAssertNil(index.choices[.division])
        }
        for name in ["蒙古字韻", "集韻", "蘇州評彈音韻"] {
            let index = try RimeIndex(book: name)
            XCTAssertEqual(index.sortableAxes, [.tone])
        }
        for book in ["王力", "李方桂"] {
            let index = try RimeIndex(book: book)
            XCTAssertEqual(index.sortableAxes, [.initial, .final])
            let dong = try XCTUnwrap(index.readings("東").first)
            let final = index[dong].caption
            let rows = index.page(dong.heading, initial: "", options: RimeOptions(filters: [.final: [final]])).rows
            XCTAssertFalse(rows.isEmpty)
            XCTAssertTrue(rows.allSatisfy { index[$0].caption == final })
        }
        XCTAssertEqual(try RimeIndex(book: "分韻撮要").sortableAxes, [.tone, .initial])
        XCTAssertEqual(try RimeIndex(book: "西儒耳目資").sortableAxes, [.initial])
        let zheng = try RimeIndex(book: "鄭張尚芳")
        XCTAssertEqual(zheng.sortableAxes, [.source])
        XCTAssertTrue(zheng.page(0, initial: "", options: RimeOptions()).tones.isEmpty)
        XCTAssertTrue(try RimeIndex(book: "古音匯纂").choices.isEmpty)
    }
}

extension RimeIndexTests {
    func testFilteredPagesAndInitialChoicesAgreeWithReverseLookup() throws {
        for book in RimeCategory.allCases.flatMap(\.books) {
            let index = try RimeIndex(book: book)
            var options = RimeOptions(order: Array(index.sortableAxes.reversed()))
            if let tone = index.choices[.tone]?.first { options.toggle(tone, for: .tone) }
            let visible = index.visibleHeadings(options)
            for heading in index.headings.indices {
                let all = index.locations(heading).filter { options.accepts(index[$0].features) }
                XCTAssertEqual(visible.contains(heading), !all.isEmpty, book)
                let page = index.page(heading, initial: "", options: options)
                XCTAssertEqual(page.rows, index.arranged(all, options: options), book)
                XCTAssertEqual(page.initials, GyIndex.ordered(all.map { index[$0].initial }).filter { !$0.isEmpty }, book)
                if let initial = page.initials.last {
                    let filtered = index.page(heading, initial: initial, options: options)
                    XCTAssertEqual(filtered.initials, page.initials, book)
                    XCTAssertEqual(filtered.rows, page.rows.filter { index[$0].initial == initial }, book)
                }
            }
        }
    }

    func testComparisonMatchesReferenceAcrossHeadings() throws {
        let index = try RimeIndex(book: "廣韻")
        let all = index.headings.indices.flatMap { index.locations($0) }
        let target = try XCTUnwrap(index.readings("行").last)
        let reading = try XCTUnwrap(index[target].guangyun)
        let combinations: [Set<GyField>] = [[], [.she], [.rhyme], [.tone, .division], Set(GyField.allCases)]
        for fields in combinations {
            let expected = all.filter { index[$0].guangyun?.matches(reading, fields: fields) == true }
            XCTAssertEqual(index.matching(reading, fields: fields), expected)
        }
    }
}

extension RimeIndexTests {
    func testToneFamiliesPreserveEveryReadingAndSourceHeading() throws {
        for (book, count, titles) in [("集韻", 4486, 206), ("平水韻", 3884, 106)] {
            let index = try RimeIndex(book: book)
            XCTAssertTrue(index.directory.allSatisfy { $0.title.isEmpty })
            let sourceNames = index.headings.flatMap(\.sections).map { $0.label.components(separatedBy: " · ")[0] }
            XCTAssertEqual(Set(sourceNames).count, titles)
            XCTAssertEqual(index.headings.indices.reduce(0) { $0 + index.locations($1).count }, count)
            let dong = try XCTUnwrap(index.headings.firstIndex { $0.name == "東" })
            XCTAssertEqual(index.page(dong, initial: "", options: RimeOptions()).tones, ["平東", "上董", "去送", "入屋"])
            for i in index.headings.indices {
                let page = index.page(i, initial: "", options: RimeOptions())
                XCTAssertEqual(Set(page.tones).count, page.tones.count)
                var combined = [RimeLocation]()
                for tone in page.tones {
                    let slice = index.page(i, initial: "", options: RimeOptions(), tone: tone)
                    XCTAssertEqual(slice.tones, page.tones)
                    XCTAssertFalse(slice.rows.isEmpty)
                    XCTAssertTrue(slice.rows.allSatisfy { index[$0].features.tone == String(tone.prefix(1)) })
                    combined += slice.rows
                }
                XCTAssertEqual(combined, page.rows)
            }
            let upper = index.page(dong, initial: "", options: RimeOptions(), tone: "上董")
            XCTAssertTrue(upper.rows.contains { index[$0].characters.contains("董") })
            var options = RimeOptions()
            options.toggle("入", for: .tone)
            XCTAssertEqual(index.page(dong, initial: "", options: options).tones, ["入屋"])
        }
    }

    func testIrregularFamiliesAndCombinedDivision() throws {
        let ji = try RimeIndex(book: "集韻")
        func tones(_ name: String) throws -> [String] {
            let i = try XCTUnwrap(ji.headings.firstIndex { $0.name == name })
            return ji.page(i, initial: "", options: RimeOptions()).tones
        }
        XCTAssertEqual(try tones("祭"), ["去祭"])
        XCTAssertEqual(try tones("臻"), ["平臻", "入櫛"])
        XCTAssertEqual(try tones("冬"), ["平冬", "去宋", "入𣵽"])
        XCTAssertEqual(try tones("山").last, "入黠")
        let ps = try RimeIndex(book: "平水韻")
        let zheng = try XCTUnwrap(ps.headings.firstIndex { $0.name == "蒸" })
        let upper = ps.page(zheng, initial: "", options: RimeOptions(), tone: "上迥")
        let names = Set(upper.rows.map { ps.headings[zheng].sections[$0.section].label })
        XCTAssertEqual(names, ["上声24迥 · 上聲42拯", "上声24迥 · 上聲43等"])
        let gy = try RimeIndex(book: "廣韻")
        let all = gy.headings.indices.flatMap { gy.locations($0) }
        for division in ["三", "三A", "三B", "三C"] {
            let rows = gy.arranged(all, options: RimeOptions(filters: [.division: [division]]))
            let first = try XCTUnwrap(rows.first)
            let group = try XCTUnwrap(gy[first].guangyun)
            XCTAssertEqual(group.value(.division), division)
            XCTAssertEqual(gy.matching(group, fields: [.division]), rows)
        }
    }
}

extension RimeIndexTests {
    func testLookupNotesFollowTheMatchedHeadword() throws {
        let index = try RimeIndex(book: "廣韻")
        let words = try index.lookup("鶇、東鶇 凇 行🧭")
        XCTAssertEqual(words.map(\.word), ["鶇", "東", "凇", "行", "🧭"])
        let sameGroup = try XCTUnwrap(words[0].matches.first)
        XCTAssertEqual(sameGroup, words[1].matches.first)
        let group = index[sameGroup]
        let bird = try XCTUnwrap(words[0].offsets[sameGroup]?.first)
        XCTAssertEqual(group.characters[bird], "鶇")
        XCTAssertTrue(group.notes[bird].hasPrefix("鶇鵍鳥名"))
        XCTAssertEqual(words[1].offsets[sameGroup], [0])
        let alias = try XCTUnwrap(words[2].matches.first { index[$0].characters.contains("淞〈凇〉") })
        let aliasOffset = try XCTUnwrap(words[2].offsets[alias]?.first)
        XCTAssertEqual(index[alias].characters[aliasOffset], "淞〈凇〉")
        XCTAssertTrue(index[alias].notes[aliasOffset].hasPrefix("凍落皃"))
        XCTAssertGreaterThan(words[3].matches.count, 1)
        XCTAssertTrue(words[4].offsets.isEmpty)
        for book in RimeCategory.allCases.flatMap(\.books) {
            let source = try RimeIndex(book: book)
            for word in try source.lookup("东東董行先一") {
                XCTAssertEqual(word.matches, source.readings(word.word))
                for location in word.matches {
                    let offsets = try XCTUnwrap(word.offsets[location])
                    XCTAssertFalse(offsets.isEmpty, book + word.word)
                    for offset in offsets {
                        let entry = source[location]
                        XCTAssertTrue(entry.characters.indices.contains(offset))
                        XCTAssertTrue(entry.notes.isEmpty || entry.notes.indices.contains(offset))
                    }
                }
            }
        }
    }
}

extension RimeIndexTests {
    func testToneTabsUseActualRowsAcrossSections() throws {
        for book in RimeCategory.allCases.flatMap(\.books) {
            let index = try RimeIndex(book: book)
            for i in index.headings.indices {
                let all = index.page(i, initial: "", options: RimeOptions())
                XCTAssertEqual(all.tones.count, Set(all.tones).count)
                if index.choices[.tone] == nil {
                    XCTAssertTrue(all.tones.isEmpty, book)
                    continue
                }
                var seen = Set<RimeLocation>()
                for tone in all.tones {
                    let rows = index.page(i, initial: "", options: RimeOptions(), tone: tone).rows
                    XCTAssertFalse(rows.isEmpty, book)
                    for row in rows {
                        XCTAssertTrue(seen.insert(row).inserted, book)
                        let section = index.headings[i].sections[row.section]
                        XCTAssertEqual(section.toneLabel ?? index[row].features.tone, tone, book)
                    }
                }
                XCTAssertEqual(seen, Set(all.rows), book)
            }
        }
        let gy = try RimeIndex(book: "廣韻")
        XCTAssertEqual(gy.page(0, initial: "", options: RimeOptions()).tones, ["平東", "上董", "去送", "入屋"])
        let geng = try XCTUnwrap(gy.headings.firstIndex { $0.name == "庚" })
        XCTAssertTrue(gy.page(geng, initial: "", options: RimeOptions()).tones.contains("入陌"))
        let zy = try RimeIndex(book: "中原音韻")
        XCTAssertTrue(Set(zy.choices[.tone] ?? []).isSuperset(of: ["入作上", "入作陽", "入作去", "去作陽"]))
        XCTAssertEqual(zy.page(0, initial: "", options: RimeOptions()).tones, ["陰", "陽", "上", "去"])
    }

    func testPerBookSettingsRestoreSourceOrderAndDiscardStaleFields() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let wang = try RimeIndex(book: "王力")
        let li = try RimeIndex(book: "李方桂")
        let draft = RimeOptions(order: [.initial, .initial, .tone, .final],
                                filters: [.initial: ["t", "obsolete"], .tone: ["上"]])
        defaults.set(try JSONEncoder().encode(draft), forKey: RimeOptions.key(wang.book))
        XCTAssertEqual(wang.restoredOptions(defaults: defaults), RimeOptions(order: [.initial, .final], filters: [.initial: ["t"]]))
        XCTAssertEqual(li.restoredOptions(defaults: defaults), RimeOptions(order: [.final, .initial]))
        defaults.set(try JSONEncoder().encode(RimeOptions()), forKey: RimeOptions.key(wang.book))
        XCTAssertEqual(wang.restoredOptions(defaults: defaults), RimeOptions())
    }
}

extension RimeIndexTests {
    func testGuangyunAndPingshuiUseSelectedDictionaryTranscriptions() throws {
        let gy = try RimeIndex(book: "廣韻")
        let dong = try XCTUnwrap(gy.readings("東").first)
        let raw = try XCTUnwrap(gy[dong].commonReading)
        XCTAssertEqual(raw.components(separatedBy: "/").count, 24)
        let ps = try RimeIndex(book: "平水韻")
        let psDong = try XCTUnwrap(ps.readings("東").first)
        XCTAssertEqual(ps[psDong].commonReading, raw)
        var settings = ReadingFormatPreferences()
        func render(_ book: String) -> [ToneDisplay.Part] {
            RimeReadings.parts(raw, book: book, preferences: settings, style: "hanzi", pitch: "number")
        }
        XCTAssertEqual(render("廣韻").first?.base, "toung")
        settings.values["mc_display"] = ["1", "109", "200", "400"]
        let parts = render("廣韻")
        XCTAssertEqual(parts.map(\.base).joined(), "tuwng tuŋ")
        XCTAssertEqual(parts.last?.tone, "平")
        XCTAssertEqual(parts.compactMap(\.spokenForm), ["tuŋ"])
        XCTAssertEqual(Array(render("平水韻").dropFirst()), parts)
        settings.values["mc_display"] = ["200", "400"]
        XCTAssertTrue(render("廣韻").isEmpty)
        XCTAssertTrue(render("平水韻").isEmpty)
    }

    func testZhongyuanAndRegionalReadingsStayWithTheirCharacters() throws {
        let zy = try RimeIndex(book: "中原音韻")
        let dong = try XCTUnwrap(zy.readings("東").first)
        let raw = try XCTUnwrap(zy[dong].commonReading)
        var settings = ReadingFormatPreferences()
        settings.values["zyyy_display"] = ["2", "4"]
        let forms = RimeReadings.parts(raw, book: zy.book, preferences: settings, style: "hanzi", pitch: "hidden")
        XCTAssertEqual(forms.compactMap(\.spokenForm), ["twoŋ1", "tuŋ1"])
        XCTAssertEqual(forms.filter { !$0.tone.isEmpty }.map(\.tone), ["陰平", "陰平"])

        let fy = try RimeIndex(book: "分韻撮要")
        let su = try XCTUnwrap(fy.readings("蘇").first)
        let group = fy[su]
        XCTAssertNil(group.commonReading)
        for (word, syllable) in [("蘇", "su"), ("騷", "sou")] {
            let offset = try XCTUnwrap(group.characters.firstIndex(of: word))
            let form = try XCTUnwrap(group.individualReading(at: offset))
            let parts = RimeReadings.parts(form, book: fy.book, preferences: settings, style: "hanzi", pitch: "number")
            XCTAssertEqual(parts.first?.base, syllable)
            XCTAssertEqual(parts.first?.pitch, "53")
            XCTAssertEqual(parts.first?.tone, "陰平")
            XCTAssertEqual(parts.last?.base, "  " + syllable + "1")
        }
        for book in ["西儒耳目資", "蒙古字韻", "荆音韻彙", "蘇州評彈音韻"] {
            let table = try XCTUnwrap(RimeReadings.table(for: book), book)
            XCTAssertFalse(ToneDisplay.mapping(table).isEmpty, book)
        }
    }
}
