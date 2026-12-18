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
        for mode in [MapNoteMode.onTap, .hidden, .always] {
            projection.noteMode = mode
            let point = try XCTUnwrap(projection.project(["甲"]).first)
            XCTAssertEqual(point.copyText, "ha1-")
            let expected = mode == .always ? "ha1-  銀～\nha1-  ～動" : "ha1-"
            XCTAssertEqual(point.reading, expected)
            let context = MapReadingContext(table: source, character: "行", lines: lines, showNotes: mode != .hidden, comparing: nil)
            XCTAssertEqual(context.lines.count, mode == .hidden ? 1 : 2)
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
