import Foundation

enum MapToneStyle: String, CaseIterable, Codable {
    case numbers = "調值", curves = "調線", both = "兩者"
}

extension MapTone {
    var category: String { MapTonePattern.Cell.slot(for: self).category }
}

// The archive label stays available for details. The category is shared by
// the grid, per-category map, and the columns of the comparison table.
struct MapTonePattern: Codable, Equatable {
    struct Cell: Codable, Equatable {
        enum Row: Int, Codable { case yin, yang, single }
        let row: Row
        let column: Int
        let name: String
        let category: String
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
            let slot = Self.slot(for: tone)
            row = slot.row
            column = slot.column
            qualifier = slot.qualifier
            category = slot.category
        }

        struct Slot {
            let row: Row
            let column: Int
            let qualifier: String
            let category: String
        }

        // _詳情.py:getTones stores the eight-tone number in fields[1]. The
        // dictionary key can be remapped, and fields[2] uses a different scale.
        // A trailing subdivision letter (7a, 7b, …) does not switch registers.
        private static func register(_ number: String?) -> Row {
            guard let bytes = number?.utf8, let first = bytes.first, let last = bytes.last,
                  (49...56).contains(first), bytes.count == 1 ||
                  (bytes.count == 2 && (97...122).contains(last)) else { return .single }
            return first.isMultiple(of: 2) ? .yang : .yin
        }

        static func slot(for tone: MapTone) -> Slot {
            if let slot = slots[tone.name] {
                if slot.row != .single { return slot }
                let row = register(tone.number)
                if row == .single { return slot }
                let prefix = row == .yin ? "陰" : "陽"
                return Slot(row: row, column: slot.column, qualifier: slot.qualifier,
                            category: prefix + slot.category)
            }
            // Keep compound and local names intact. Mixed-register mergers
            // have no single row. Never assign a shared name to a blank label.
            let yin = tone.name.contains { $0 == "陰" || $0 == "隂" || $0 == "阴" }
            let yang = tone.name.contains { $0 == "陽" || $0 == "阳" }
            let row: Row
            if yin && yang { row = .single }
            else if yin { row = .yin }
            else if yang { row = .yang }
            else { row = register(tone.number) }
            return Slot(row: row, column: -1, qualifier: "", category: tone.name)
        }

        private static let slots: [String: Slot] = {
            var result = [String: Slot]()
            for (column, heading) in MapTonePattern.headings.enumerated() {
                for (prefix, row) in [("陰", Row.yin), ("陽", Row.yang), ("", Row.single)] {
                    let name = prefix + heading
                    for suffix in ["", "甲", "乙", "丙", "a", "b", "c"] {
                        let category = name + suffix
                        let slot = Slot(row: row, column: column, qualifier: suffix, category: category)
                        result[category] = slot
                        result[name + "聲" + suffix] = slot
                        result[name + "声" + suffix] = slot
                    }
                    if row != .single {
                        for qualifier in ["上", "中", "下", "全", "次", "舒"] {
                            let category = qualifier + name
                            result[category] = Slot(row: row, column: column, qualifier: qualifier, category: category)
                        }
                    }
                }
                result["隂" + heading] = result["陰" + heading]
                result["阴" + heading] = result["陰" + heading]
                result["阳" + heading] = result["陽" + heading]
            }
            return result
        }()
    }

    static let headings = ["平", "上", "去", "入"]
    // Keep every source record, including repeated labels and equal values
    // in distinct classes. Equal labels can occupy opposite register rows.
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
        var seen = Array(repeating: Set<String>(), count: 3)
        for item in records {
            if item.column >= 0 && seen[item.row.rawValue].insert(item.name).inserted { primary.append(item) }
            else { overflow.append(item) }
        }
        cells = primary.sorted {
            if $0.column != $1.column { return $0.column < $1.column }
            return $0.row.rawValue < $1.row.rawValue
        }
        extras = overflow
    }
}
