#if DEBUG
import Foundation

enum UITestFixtures {
    // Never point a destructive UI test at the user's table store or trash.
    static let withdrawnRoot: URL? = {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--ui-fixture"), args.contains("--withdrawn-fixture") else { return nil }
        return FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }()

    static func seedWithdrawnTables(in root: URL, tables: [TablePackage]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let filename = UUID().uuidString + ".db"
        let db = try SQLiteConnection(url: root.appendingPathComponent(filename), readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE langs USING fts5(字組, 語言, 讀音, 註釋, columnsize=0)")
        _ = try db.rows("CREATE VIRTUAL TABLE info USING fts5(簡稱, 語言)")
        _ = try db.rows("CREATE VIRTUAL TABLE mcpdict USING fts5(漢字)")
        for table in tables {
            _ = try db.rows("INSERT INTO langs VALUES ('中',?, 'tɕiɔŋ1','')", [table.name])
            _ = try db.rows("INSERT INTO info VALUES (?,?)", [table.name, table.fullName])
        }
        let state = TableInstallation(catalogVersion: "ui-test", tables: tables, databaseFile: filename)
        try JSONEncoder().encode(state).write(to: root.appendingPathComponent("index.json"), options: .atomic)
    }

    static func installWords() async throws -> [WordTable] {
        let tables = WordSource.allCases.map {
            WordTable(source: $0, name: "示例語言點", location: catalog.tables[0].location, area: "")
        }
        let common = ["日頭", "jit", "太陽", ""]
        try await WordStore.shared.replace(tables[0], rows: [common, ["月光", "ŋyt", "月亮", ""]])
        try await WordStore.shared.replace(tables[1], rows: [common, ["落雨", "lok", "下雨", ""]])
        return tables
    }
    static func database() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ui-fixture.db")
        let db = try SQLiteConnection(url: url, readOnly: false)
        _ = try db.rows("CREATE VIRTUAL TABLE IF NOT EXISTS langs USING fts5(字組, 語言, 讀音, 註釋)")
        _ = try db.rows("DELETE FROM langs")
        _ = try db.rows("INSERT INTO langs VALUES (?,?,?,?)", ["中", "示例語言點", "tɕiɔŋ1", ""])
        if ProcessInfo.processInfo.arguments.contains("--dense-dictionary-fixture") {
            _ = try db.rows("DELETE FROM langs")
            try db.transaction {
                try db.batch("INSERT INTO langs VALUES ('中', ?, ?, ?)") { insert in
                    for i in 0..<3306 {
                        try insert(["點\(i)", i == 3305 ? "zu1" : "a1", i == 3305 ? "末組定位" : ""])
                    }
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--grid-fixture") {
            for (language, first) in [("甲", "k"), ("乙", "t"), ("丙", "p")] {
                for char in ["中", "文"] {
                    let note = char == "文" && language == "乙" ? String(repeating: "廣韻長註", count: 12) : language + char
                    _ = try db.rows("INSERT INTO langs VALUES (?,?,?,?)", [char, language, first + "a1", note])
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--long-results-fixture") {
            for index in 0..<35 {
                _ = try db.rows("INSERT INTO langs VALUES (?,?,?,?)", ["中", "示例語言點", "a\(index)", String(repeating: "完整注釋內容", count: 20)])
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--map-search-fixture") {
            _ = try db.rows("INSERT INTO langs VALUES (?,?,?,?)", ["输 輸", "示例語言點", "su1", "運送貨物的完整註釋"])
        }
        if ProcessInfo.processInfo.arguments.contains("--multi-correspondence-fixture") {
            for (name, reading) in [("示例語言點乙", "siŋ1"), ("示例語言點丙", "tsuŋ1")] {
                _ = try db.rows("INSERT INTO langs VALUES (?,?,?,?)", ["中", name, reading, ""])
            }
        }
        return url
    }
    static var catalog: TableCatalog {
        let commit = String(repeating: "a", count: 40)
        let table = TablePackage(id: String(repeating: "a", count: 24), name: "示例語言點", fullName: "示例語言點", atlas: ["漢語", "官話", "北京"], dictionary: ["漢語"], administrative: ["北京", "", "東城", "示例街道"], source: "UI test", sourceCommit: commit, recordCount: 1, size: 100, sha256: String(repeating: "b", count: 64), url: URL(string: "https://github.com/example/data/releases/download/test/test.db")!, metadata: ["省":"北京", "市":"", "縣":"東城", "鎮":"示例街道", "維護人":"測試維護人", "簡稱":"示例語言點"], location: TableLocation(longitude: 116.4, latitude: 39.9), atlasColor: "#008080", dictionaryColor: "#008080")
        var tables = [table]
        if ProcessInfo.processInfo.arguments.contains("--map-gesture-fixture") {
            // One unmatched neighbor provides a scale reference without changing the search fit.
            tables.append(TablePackage(id: String(repeating: "b", count: 24), name: "示例語言點乙", fullName: "示例語言點乙",
                                       atlas: table.atlas, dictionary: table.dictionary, administrative: [],
                                       source: "UI test", sourceCommit: commit, recordCount: 1, size: 100,
                                       sha256: table.sha256, url: table.url,
                                       location: TableLocation(longitude: 116.4, latitude: 38.8)))
        }
        if ProcessInfo.processInfo.arguments.contains("--map-tone-fixture") {
            tables[0].metadata?["聲調"] = #"{"1":["33","1","1a","陰平","꜀"],"2":["31","2","1b","陽平","꜁"],"7":["213","7","4a","陰入","꜆"],"8":["213","8","4b","陽入","꜇"]}"#
        }
        if ProcessInfo.processInfo.arguments.contains("--grid-fixture") {
            tables = ["甲", "乙", "丙"].map { name in
                TablePackage(id: name, name: name, fullName: name, atlas: ["漢語"], dictionary: ["漢語"],
                             administrative: [], source: "UI test", sourceCommit: commit,
                             recordCount: 2, size: 100, sha256: table.sha256, url: table.url)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--multi-correspondence-fixture") {
            for (index, name) in ["示例語言點乙", "示例語言點丙"].enumerated() {
                tables.append(TablePackage(id: String(repeating: String(index + 1), count: 24), name: name, fullName: name,
                    atlas: ["漢語"], dictionary: ["漢語"], administrative: [], source: "UI test", sourceCommit: commit,
                    recordCount: 1, size: 100, sha256: table.sha256, url: table.url))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--tree-fixture") {
            tables = ["吳語", "歷史音", "民族語", "粵語"].enumerated().map { index, root in
                TablePackage(id: String(repeating: String(index + 1), count: 24), name: root + "測試點", fullName: root + "測試點", atlas: [root, root + "子區"], dictionary: [root, root + "子區"], administrative: [root], source: "UI test", sourceCommit: commit, recordCount: 1, size: 100, sha256: String(repeating: "b", count: 64), url: table.url)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--transition-fixture") {
            // Exact public path/color samples, including terminal and branching destinations.
            let rows = [
                ["南通", "下江－通泰－南通", "#CB1D7A,#7FDDE6"],
                ["如皋", "下江－通泰－如北", "#CB1D7A"],
                ["通州金沙", "兩浙－潤州－金沙", "#7FDDE6,#CB1D7A"],
                ["通東呂四", "兩浙－潤州－通東", "#7FDDE6"],
                ["贊皇", "華北－河北－冀西", "#D92E59,#FF2929"],
                ["沙河橋西", "華北－邯彰", "#FF2929"]
            ]
            tables = rows.enumerated().map { index, row in
                TablePackage(id: String(format: "%024x", index + 1), name: row[0], fullName: row[0], atlas: ["測試"], dictionary: row[1].components(separatedBy: "－"), administrative: [], source: "osfans/MCPDict", sourceCommit: commit, recordCount: 1, size: 100, sha256: table.sha256, url: table.url, metadata: ["簡稱": row[0]], dictionaryColor: row[2])
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--dense-map-fixture") {
            tables = (0..<3306).map { index in
                TablePackage(id: String(format: "%024x", index), name: "點\(index)", fullName: "點\(index)",
                             atlas: ["根\(index / 100)", "區\(index / 10)"], dictionary: ["測試"], administrative: [],
                             source: "UI test", sourceCommit: commit, recordCount: 1, size: 100,
                             sha256: table.sha256, url: table.url,
                             location: TableLocation(longitude: 105 + Double(index % 100) / 10, latitude: 25 + Double(index / 100) / 10),
                             atlasColor: "#008080", dictionaryColor: "#008080")
            }
        }
        return TableCatalog(schemaVersion: 1, version: "ui-test", sourceRepository: UpstreamTables.repository, sourceCommit: commit, scope: "", tables: tables)
    }
}
#endif
