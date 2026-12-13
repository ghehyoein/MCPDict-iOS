import Foundation

// Download identities remain stable across upgrades. The UI and queries use a
// point identity, so updating one archive cannot overwrite the other.
struct WordDirectory {
    let packages: [TablePackage]
    let pointNames: [String: String]
    let byName: [String: TablePackage]
    let archives: [String: [WordTable]]

    init(_ tables: [WordTable], reference: [TablePackage]) {
        // Full names not present in 1.0.8's local archive records, plus the
        // alternative name for 中山環城庫充話(上方話). Coordinates alone are ambiguous.
        var aliases = ["禹州話":"禹州", "固原話":"固原", "天祝話":"天祝", "子洲磚廟話":"子洲磚廟",
                       "合江話":"合江", "松桃漢話":"松桃", "達州話":"達州", "廣昌話":"廣昌",
                       "廣州白話":"廣州", "中山庫充上方話":"中山庫充", "連城羅坊崗頭話":"連城崗頭",
                       "臨武鎭南土話":"臨武鎮南", "臨武鎮南土話":"臨武鎮南"]
        var references = [String: TablePackage]()
        var atlasColors = [[String]: String](), dictionaryColors = [[String]: String]()
        for table in reference {
            references[table.name] = table
            if !table.fullName.isEmpty { aliases[table.fullName] = table.name }
            if let color = table.atlasColor, !color.isEmpty { atlasColors[table.atlas] = color }
            if let color = table.dictionaryColor, !color.isEmpty { dictionaryColors[table.dictionary] = color }
        }
        func normalized(_ name: String) -> String {
            InterfaceLanguage.text(name.trimmingCharacters(in: .whitespacesAndNewlines), script: "hans")
        }
        var names = [String: String]()
        for table in tables where table.source == .mcp {
            names[normalized(table.name)] = table.name
            if let full = table.metadata?["語言"], !full.isEmpty { names[normalized(full)] = table.name }
        }
        var sources = [String: [WordTable]](), mapping = [String: String]()
        for table in tables {
            let name = table.source == .mcp ? table.name :
                names[normalized(table.name)] ?? aliases[table.name] ?? table.name
            mapping[table.id] = name
            sources[name, default: []].append(table)
        }
        archives = sources
        pointNames = mapping
        var result = [String: TablePackage]()
        for (name, entries) in sources {
            let table = entries.first { $0.source == .mcp } ?? entries[0]
            var fields = table.metadata ?? [:]
            let parts = table.area.components(separatedBy: " · ")
            if table.metadata == nil, parts.count >= 2 {
                fields["音典分區"] = parts.last
                fields["地圖集二分區"] = parts[parts.count - 2]
                for (key, value) in zip(["省", "市", "縣"], parts.dropLast(2)) { fields[key] = value }
            }
            let ref = references[name]
            let location = table.location ?? entries.compactMap(\.location).first ?? ref?.location
            if let location { fields["經緯度"] = "\(location.longitude),\(location.latitude)" }
            func path(_ key: String) -> [String] {
                let split = (fields[key] ?? "").split { $0 == "-" || $0 == "－" }.map(String.init)
                return split.isEmpty ? ["未分類"] : split
            }
            let atlas = ref?.atlas ?? path("地圖集二分區")
            let dictionary = ref?.dictionary ?? path("音典分區")
            let admin = ref?.administrative ?? ["省", "市", "縣", "鎮", "村", "自然村"].compactMap { fields[$0] }.filter { !$0.isEmpty }
            result[name] = TablePackage(id: name, name: name, fullName: ref?.fullName ?? fields["語言"] ?? table.name,
                atlas: atlas, dictionary: dictionary, administrative: admin.isEmpty ? ["未標註行政區"] : admin,
                source: fields["字表來源"] ?? "", sourceCommit: "", recordCount: 0, size: 0, sha256: "",
                url: TableStore.catalogURL, metadata: fields.merging(ref?.metadata ?? [:]) { _, value in value },
                location: location, atlasColor: ref?.atlasColor ?? fields["地圖集二顏色"] ?? atlasColors[atlas],
                dictionaryColor: ref?.dictionaryColor ?? fields["音典顏色"] ?? dictionaryColors[dictionary])
        }
        byName = result
        packages = result.values.sorted { $0.name < $1.name }
    }
}
