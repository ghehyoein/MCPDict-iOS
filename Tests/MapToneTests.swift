import XCTest
import MapKit
@testable import MCPDictIOS

final class MapToneTests: XCTestCase {
    private func table(_ name: String, tones: String) -> TablePackage {
        TablePackage(id: name, name: name, fullName: name, atlas: [], dictionary: [], administrative: [],
                     source: "", sourceCommit: "", recordCount: 0, size: 0, sha256: "",
                     url: URL(string: "https://github.com/osfans/MCPDict")!, metadata: ["聲調": tones],
                     location: TableLocation(longitude: 120, latitude: 28))
    }

    func testRawNotesAndCompactReadingsFromCharacterSearch() async throws {
        let repo = DictionaryRepository()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋)")
        for note in ["銀～", "～動", "銀～"] {
            _ = try db.rows("INSERT INTO langs VALUES ('行','甲','ha1-',?)", [note])
        }
        try await repo.open(url)
        let result = try await repo.mapSearch("行", mode: .character, names: ["甲"])
        let group = try XCTUnwrap(result.groups["行"])
        let lines = try XCTUnwrap(group["甲"])
        XCTAssertEqual(lines.map(\.note), ["銀～", "～動"])
        let source = table("甲", tones: #"{"1":["31","1","1a","陰平",""]}"#)
        var projection = MapProjection(group: group, mode: .character, tableByName: ["甲": source],
                                       colorGrouping: .atlas, colors: [:], toneStyle: "hanzi", pitchStyle: "number")
        for mode in MapNoteMode.allCases {
            projection.noteMode = mode
            let point = try XCTUnwrap(projection.project(["甲"]).first)
            XCTAssertEqual(point.copyText, "ha1-")
            let expected = mode == .always ? "ha1-  銀～\nha1-  ～動" : "ha1-"
            XCTAssertEqual(point.reading, expected)
            XCTAssertTrue(point.opensReading == true)
            let context = MapReadingContext(table: source, character: "行", lines: lines, comparing: nil)
            XCTAssertEqual(context.lines, lines)
            XCTAssertEqual(context.lines.map(\.note), ["銀～", "～動"])
            XCTAssertEqual(point.noteParts?.count ?? 0, mode == .always ? 2 : 0)
            XCTAssertTrue(point.toneParts?.contains { $0.pitch == "31" && $0.tone == "陰平" } == true)
        }
    }

    func testToneIdentityAndMissingPoints() throws {
        let a = table("甲", tones: #"{"8":["213","8","4b","陽入",""],"7":["213","7","4a","陰入",""],"10":["24","10","","變調",""],"9a":["55","9a","","變調",""]}"#)
        let b = table("乙", tones: #"{"7":["31","7","4","入",""]}"#)
        let c = table("丙", tones: "missing")
        let tables = ["甲": a, "乙": b, "丙": c]
        let names = ["甲", "乙", "丙"]
        let index = try MapToneIndex(names: names, tables: tables)
        XCTAssertEqual(MapTone.inventory(a).map(\.id), ["7", "8", "9a", "10"])
        XCTAssertEqual(MapTone.keys(in: "tɕi7- a9a? xo10"), ["7", "9a", "10"])
        XCTAssertEqual(MapToneSelection(inventory: MapTone.inventory(a), current: "陰入").categories, ["陰入", "陽入", "變調"])
        XCTAssertEqual(index.categories, ["陰入", "陽入", "變調", "入"])
        XCTAssertEqual(index.values(for: "變調")["甲"], "55 / 24")
        XCTAssertEqual(index.values(for: "陰入"), ["甲": "213"])
        XCTAssertEqual(index.values(for: "入"), ["乙": "31"])
        let projection = MapProjection(group: [:], mode: .character, tableByName: tables, colorGrouping: .atlas,
                                       colors: ["乙": "#008899"], toneStyle: "hidden", pitchStyle: "hidden")
        let points = try projection.project(names, pitches: index.values(for: "陰入"))
        XCTAssertEqual(points.map(\.reading), ["213", "—", "—"])
        XCTAssertEqual(points[1].color, "#008899")
        XCTAssertEqual(MapTone.levels("213"), [2, 1, 3])
        XCTAssertEqual(MapTone.levels("5"), [5, 5])
        for raw in ["", "0", "51-42", "55 / 24", "—", "61"] { XCTAssertTrue(MapTone.levels(raw).isEmpty) }
    }

    func testFullCatalogToneSwitching() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "BundledTables"))
        let tables = try JSONDecoder().decode(TableCatalog.self, from: Data(contentsOf: url)).tables
        let byName = Dictionary(uniqueKeysWithValues: tables.map { ($0.name, $0) })
        let names = tables.filter { $0.location?.valid == true }.map(\.name)
        XCTAssertGreaterThan(names.count, 2000)
        let start = Date()
        let index = try MapToneIndex(names: names, tables: byName)
        let prepare = Date().timeIntervalSince(start)
        let projection = MapProjection(group: [:], mode: .character, tableByName: byName, colorGrouping: .atlas,
                                       colors: [:], toneStyle: "baSheng", pitchStyle: "curve")
        let switched = Date()
        for category in ["陰平","陽平","陰上","陽上","陰去","陽去","陰入","陽入"] {
            let points = try projection.project(names, pitches: index.values(for: category))
            XCTAssertEqual(points.count, names.count)
            XCTAssertTrue(points.contains { $0.reading != "—" })
        }
        print("TONE_MAP points=\(names.count) prepare=\(prepare) eight_switches=\(Date().timeIntervalSince(switched))")
    }
}

extension MapToneTests {
    @MainActor func testSupersededDenseLayoutCannotReplaceCurrentMap() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        let map = CachedAccessibilityMapView(frame: window.bounds)
        controller.view.addSubview(map)
        window.makeKeyAndVisible()
        let coordinator = NativeDialectMap.Coordinator { _ in }
        map.delegate = coordinator
        defer { map.delegate = nil; window.isHidden = true }
        let points = (0..<1100).map { i in
            DialectPoint(id: String(i), name: String(i), longitude: 113, latitude: 23, color: "#008080",
                         reading: "a1 " + String(repeating: "注釋", count: 40))
        }
        coordinator.update(map, points: points, fit: 0, revision: UUID())
        XCTAssertTrue(coordinator.preparingLayouts)
        await Task.yield()
        var current = points[0]
        current.reading = "31"
        current.comparisonPitch = "31"
        coordinator.update(map, points: [current], fit: 0, revision: UUID())
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(coordinator.preparingLayouts)
        XCTAssertEqual(map.annotations.count, 1)
        XCTAssertEqual((map.annotations.first as? NativeDialectMap.PointAnnotation)?.point, current)
    }
}

extension MapToneTests {
    func testPatternRetainsUnsplitDuplicateAndNonstandardCategories() throws {
        let a = table("甲", tones: #"{"1":["33","1","","陰平",""],"2":["31","2","","陽平",""],"3":["42","3","","上",""],"7":["213","7","","陰入",""],"8":["213","8","","陽入",""],"9":["","","","輕聲",""],"10":["55","","","陰平",""]}"#)
        let b = table("乙", tones: #"{"1":["51-42","","","甲調",""]}"#)
        let c = table("丙", tones: "missing")
        let tables = ["甲": a, "乙": b, "丙": c]
        let names = ["甲", "乙", "丙"]
        let index = try MapToneIndex(names: names, tables: tables, includePatterns: true)
        let pattern = try XCTUnwrap(index.patterns["甲"])
        XCTAssertEqual(pattern.cells.map(\.pitch), ["33", "31", "42", "213", "213"])
        XCTAssertEqual(pattern.cells.map(\.row), [.yin, .yang, .single, .yin, .yang])
        XCTAssertEqual(pattern.cells.map(\.column), [0, 0, 1, 3, 3])
        XCTAssertEqual(pattern.extraCount, 2)
        XCTAssertTrue(pattern.summary.contains("輕聲 —"))
        XCTAssertEqual(index.values(for: "陰平")["甲"], "33 / 55")
        let projection = MapProjection(group: [:], mode: .character, tableByName: tables,
                                       colorGrouping: .atlas, colors: ["甲": "#007788"],
                                       toneStyle: "hidden", pitchStyle: "hidden")
        for style in MapToneStyle.allCases {
            var options = MapToneOptions()
            options.showValues = style != .curves
            options.showCurves = style != .numbers
            let points = try projection.project(names, patterns: index.patterns, options: options)
            XCTAssertEqual(points.map(\.reading), ["", "甲調 51-42", "—"])
            XCTAssertEqual(points[0].tonePattern?.style, style)
            XCTAssertEqual(points[0].color, "#007788")
            XCTAssertTrue(points.allSatisfy { $0.opensReading == true })
        }
    }

    func testOldSettingsMigrateOnceWithoutResettingCustomColors() throws {
        let suite = "mcpdict-test-" + UUID().uuidString
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        storage.set("隱藏", forKey: "mapCharacterNotes")
        storage.set("調線", forKey: "mapTonePatternStyle")
        ToneMapDisplay.migrate(storage)
        XCTAssertEqual(MapNoteMode.allCases, [.onTap, .always])
        XCTAssertEqual(storage.string(forKey: "mapCharacterNotes"), "按點查看")
        XCTAssertNil(storage.object(forKey: "mapTonePatternStyle"))
        var options = MapToneOptions.load(try XCTUnwrap(storage.string(forKey: MapToneOptions.key)))
        XCTAssertFalse(options.showValues)
        XCTAssertTrue(options.showCurves)
        options.yinHex = "#00AABB"
        storage.set(options.encoded, forKey: MapToneOptions.key)
        storage.set("始終顯示", forKey: "mapCharacterNotes")
        ToneMapDisplay.migrate(storage)
        XCTAssertEqual(storage.string(forKey: "mapCharacterNotes"), "始終顯示")
        XCTAssertEqual(MapToneOptions.load(storage.string(forKey: MapToneOptions.key) ?? ""), options)
    }

    func testCategoryRetainsMultipleValuesAndFallbackAfterPointSelectionChanges() throws {
        let tables = ["甲": table("甲", tones: #"{"1":["55","","","陰平",""],"2":["31","","","陰平",""]}"#),
                      "乙": table("乙", tones: #"{"1":["51-42","","","甲調",""]}"#),
                      "丙": table("丙", tones: "missing")]
        let names = ["乙", "甲", "丙"]
        let index = try MapToneIndex(names: names, tables: tables, includePatterns: true)
        XCTAssertTrue(index.includesPatterns)
        XCTAssertEqual(index.categories, ["陰平", "甲調"])
        let projection = MapProjection(group: [:], mode: .character, tableByName: tables,
                                       colorGrouping: .atlas, colors: [:], toneStyle: "hidden", pitchStyle: "hidden")
        var display = ToneMapDisplay(mode: .category, focus: "舊調")
        display.focus = display.selection(in: index.categories)
        XCTAssertEqual(display.focus, "陰平")
        XCTAssertEqual(display.selection(in: ["甲調"]), "甲調")
        XCTAssertEqual(display.selection(in: []), "")
        let points = try projection.project(names, pitches: index.values(for: display.focus),
                                            patterns: index.patterns, display: display)
        XCTAssertEqual(points.map(\.reading), ["—", "55 / 31", "—"])
        XCTAssertTrue(points.allSatisfy { $0.tonePattern?.mode == .category && $0.opensReading == true })
        display.mode = .chart
        XCTAssertEqual(display.selection(in: ["甲調"]), "")
        let charts = try projection.project(names, patterns: index.patterns, display: display)
        XCTAssertEqual(charts[1].tonePattern?.highlight, "陰平")
        XCTAssertEqual(charts[1].tonePattern?.mode, .chart)
        XCTAssertEqual(index.patterns["甲"]?.mode, .grid)
    }

    @MainActor func testGridTapAndReuseBetweenReadingAndGrid() throws {
        let table = table("甲", tones: #"{"1":["33","1","","陰平",""]}"#)
        var point = try XCTUnwrap(DialectPoint.make(table, grouping: .atlas, reading: "a1"))
        let view = LabelAnnotationView(annotation: nil, reuseIdentifier: "test")
        view.configure(point, fontSize: 16) {}
        XCTAssertEqual(view.readingText.text, "a1")
        var inspected = ""
        view.inspect = { inspected = $0 }
        point.reading = ""
        point.opensReading = true
        point.tonePattern = MapTonePattern(MapTone.inventory(table))
        view.configure(point, fontSize: 16) {}
        let full = view.bounds
        let control = try XCTUnwrap(view.hitTest(CGPoint(x: full.midX, y: full.midY), with: nil) as? UIControl)
        control.sendActions(for: .touchUpInside)
        XCTAssertEqual(inspected, "甲")
        XCTAssertNil(view.readingView)
        view.configure(point, fontSize: 16, compact: true) {}
        XCTAssertLessThan(view.bounds.height, full.height)
        view.prepareForReuse()
        point.tonePattern = nil
        point.reading = "a2"
        view.configure(point, fontSize: 16) {}
        XCTAssertEqual(view.readingText.text, "a2")
    }
}
