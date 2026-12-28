import Foundation

enum MapToneStyle: String, CaseIterable, Codable {
    case numbers = "調值", curves = "調線", both = "兩者"
}

// Classify only explicit source names. Coalesced or unfamiliar labels stay intact.
struct MapTonePattern: Codable, Equatable {
    struct Cell: Codable, Equatable {
        enum Row: Int, Codable { case yin, yang, single }
        let row: Row
        let column: Int
        let name: String
        let id: String
        let pitch: String
        let levels: [Int]
        let qualifier: String

        var label: String { name.isEmpty ? id : name }
        var value: String { pitch.isEmpty ? "—" : pitch }

        init(_ tone: MapTone) {
            name = tone.name
            id = tone.id
            pitch = tone.pitch
            levels = MapTone.levels(tone.pitch)
            if let key = Self.slots[tone.name] {
                row = key.row
                column = key.column
                qualifier = key.qualifier
            } else {
                row = .single
                column = -1
                qualifier = ""
            }
        }

        private struct Slot {
            let row: Row
            let column: Int
            let qualifier: String
        }
        private static let slots: [String: Slot] = {
            var result = [String: Slot]()
            for (column, heading) in MapTonePattern.headings.enumerated() {
                for (prefix, row) in [("陰", Row.yin), ("陽", Row.yang), ("", Row.single)] {
                    let name = prefix + heading
                    result[name] = Slot(row: row, column: column, qualifier: "")
                    result[name + "聲"] = Slot(row: row, column: column, qualifier: "聲")
                    for suffix in ["甲", "乙", "丙", "a", "b"] {
                        result[name + suffix] = Slot(row: row, column: column, qualifier: suffix)
                    }
                    if row != .single {
                        for qualifier in ["上", "中", "下", "全", "次", "舒"] {
                            result[qualifier + name] = Slot(row: row, column: column, qualifier: qualifier)
                        }
                    }
                }
                result["隂" + heading] = Slot(row: .yin, column: column, qualifier: "")
            }
            return result
        }()
    }

    static let headings = ["平", "上", "去", "入"]
    // Keep every source record, including repeated labels and equal values
    // in distinct classes. The primary grid contains one cell per source label.
    let cells: [Cell]
    let extras: [Cell]
    var extraCount: Int { extras.count }
    let summary: String
    var mode: MapToneMode = .grid
    var options = MapToneOptions()
    var highlight = ""
    var style: MapToneStyle {
        get { options.showCurves ? (options.showValues ? .both : .curves) : .numbers }
        set {
            options.showCurves = newValue != .numbers
            options.showValues = newValue != .curves
        }
    }

    init(_ tones: [MapTone]) {
        let records = tones.map(Cell.init)
        summary = records.map { $0.label + " " + $0.value }.joined(separator: " · ")
        var primary = [Cell]()
        var overflow = [Cell]()
        var seen = Set<String>()
        for item in records {
            if item.column >= 0 && seen.insert(item.name).inserted { primary.append(item) }
            else { overflow.append(item) }
        }
        cells = primary.sorted {
            if $0.column != $1.column { return $0.column < $1.column }
            return $0.row.rawValue < $1.row.rawValue
        }
        extras = overflow
    }
}
