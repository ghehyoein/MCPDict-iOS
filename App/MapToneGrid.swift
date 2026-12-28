import UIKit

enum MapToneScale: Equatable {
    case full, compact, overview

    // Hysteresis avoids switching layouts repeatedly at the edge of a zoom level.
    func adjusted(metersPerPoint: Double, points: Int) -> Self {
        guard points > 6 else { return .full }
        if metersPerPoint >= (self == .overview ? 1450 : 1650) { return .overview }
        if metersPerPoint >= (self == .full ? 400 : 340) { return .compact }
        return .full
    }
}

extension MapTonePattern {
    var visibleTones: [Cell] {
        if mode == .category {
            guard !highlight.isEmpty else { return [] }
            return cells.filter { $0.name == highlight } + extras.filter { $0.name == highlight }
        }
        // A second reading in a primary class must survive the extras toggle.
        guard !options.showExtras else { return cells + extras }
        return cells + extras.filter { $0.column >= 0 || (mode == .chart && !highlight.isEmpty && $0.name == highlight) }
    }

    func ink(_ item: Cell) -> UIColor {
        if mode == .category && options.colorByContour {
            return options.color(MapContour(levels: item.levels))
        }
        switch item.row {
        case .yin: return options.yin
        case .yang: return options.yang
        case .single: return .label
        }
    }
}

// One Core Graphics surface per point. The layout is computed on configuration,
// not on every paint, and scales with the map rather than the database size.
struct MapToneGrid {
    typealias Cell = MapTonePattern.Cell
    let pattern: MapTonePattern
    let scale: MapToneScale
    let size: CGSize
    let unit: CGFloat
    let style: MapToneStyle
    let layout: Layout

    enum Layout {
        case count(Int)
        case table(Columns, [Cell])
        case chart([Cell], [Cell])
        case category([Cell])
        case list([Cell])
    }

    struct Columns {
        var yin = Array(repeating: [Cell](), count: 4)
        var yang = Array(repeating: [Cell](), count: 4)
        var single = Array(repeating: [Cell](), count: 4)
        var upper = 1
        var lower = 1

        init(_ main: [Cell]) {
            for item in main where item.column >= 0 {
                switch item.row {
                case .yin: yin[item.column].append(item)
                case .yang: yang[item.column].append(item)
                case .single: single[item.column].append(item)
                }
            }
            upper = max(1, yin.map(\.count).max() ?? 0)
            lower = max(1, yang.map(\.count).max() ?? 0)
            let unsplit = single.map(\.count).max() ?? 0
            if upper + lower < unsplit { lower = unsplit - upper }
        }
    }

    init(pattern: MapTonePattern, scale requested: MapToneScale) {
        self.pattern = pattern
        let scale: MapToneScale = pattern.options.autoScale ? requested : .full
        self.scale = scale
        let unit = CGFloat(min(25, max(5, pattern.options.fontSize))) * (scale == .full ? 1 : 0.86)
        self.unit = unit
        let style: MapToneStyle = scale != .full && pattern.options.showValues ? .numbers : pattern.style
        self.style = style
        let row = Self.rowUnits(style)
        let labels = pattern.options.showLabels
        let header: CGFloat = labels ? 1.25 : 0
        var height: CGFloat
        var width: CGFloat
        if pattern.mode != .category && scale == .overview {
            let count = pattern.options.showExtras ? pattern.cells.count + pattern.extras.count : pattern.visibleTones.count
            layout = .count(count)
            height = 1.35
            width = 2.3
        } else {
            let items = pattern.visibleTones
            switch pattern.mode {
            case .grid where !pattern.cells.isEmpty:
                let columns = Columns(items)
                // A source can explicitly record both a plain and a split class.
                // In that case keep the plain entry separate below the grid.
                let foot = items.filter {
                    $0.column < 0 || ($0.row == .single &&
                        (!columns.yin[$0.column].isEmpty || !columns.yang[$0.column].isEmpty))
                }
                layout = .table(columns, foot)
                height = header + row * CGFloat(columns.upper + columns.lower)
                if !foot.isEmpty { height += Self.listUnits(foot.count) }
                width = scale == .full ? 12.5 : 10
            case .chart where items.contains(where: { !$0.levels.isEmpty }):
                let legend = items.filter { item in
                    if !pattern.highlight.isEmpty { return pattern.highlight == item.name }
                    return scale == .full && (labels || pattern.options.showValues || item.levels.isEmpty)
                }
                layout = .chart(items, legend)
                width = scale == .full ? 12.5 : 9
                height = (scale == .full ? 5.25 : 3.8) + Self.listUnits(legend.count)
            case .category:
                layout = .category(items)
                let title = labels && scale == .full
                width = title ? max(3.8, min(8, CGFloat(pattern.highlight.count))) : 3.25
                if items.contains(where: { $0.value.count > 4 }) { width = max(width, 5.5) }
                height = (title ? header : 0) + row * CGFloat(max(1, items.count))
            default:
                layout = .list(items)
                width = items.isEmpty ? 2.3 : (items.count > 1 ? 12.5 : 6.25)
                height = max(1.35, Self.listUnits(items.count))
            }
        }
        size = CGSize(width: ceil(width * unit + 6), height: ceil(height * unit + 4))
    }

    private static func rowUnits(_ style: MapToneStyle) -> CGFloat {
        style == .both ? 2.35 : 1.39
    }

    private static func listUnits(_ count: Int) -> CGFloat {
        count == 0 ? 0 : CGFloat((count + 1) / 2) * 1.38 + 0.2
    }

    func draw(in context: CGContext, bounds: CGRect) {
        let area = bounds.insetBy(dx: 3, dy: 2)
        let pen = MapTonePen(context, pattern: pattern, size: unit)
        switch layout {
        case .count(let count):
            pen.text(count == 0 ? "—" : String(count), in: area)
        case let .table(columns, foot):
            let tableHeight = area.height - Self.listUnits(foot.count) * unit
            let (grid, footer) = area.divided(atDistance: tableHeight, from: .minYEdge)
            drawTable(columns, in: grid, pen: pen)
            drawList(foot, in: footer, pen: pen)
        case let .chart(items, legend):
            let chartHeight = area.height - Self.listUnits(legend.count) * unit
            let (chart, footer) = area.divided(atDistance: chartHeight, from: .minYEdge)
            pen.chart(items, in: chart, numbered: scale == .full)
            drawList(legend, in: footer, pen: pen)
        case .category(let items):
            let headerHeight = pattern.options.showLabels && scale == .full ? unit * 1.25 : 0
            let (header, rows) = area.divided(atDistance: headerHeight, from: .minYEdge)
            if headerHeight > 0 { pen.text(pattern.highlight, in: header, caption: true) }
            drawStack(items, in: rows, pen: pen, qualified: false)
        case .list(let items):
            if items.isEmpty { pen.text("—", in: area, color: .secondaryLabel) }
            else { drawList(items, in: area, pen: pen) }
        }
    }

    private func drawTable(_ columns: Columns, in area: CGRect, pen: MapTonePen) {
        let width = area.width / 4
        let titleHeight = pattern.options.showLabels ? unit * 1.25 : 0
        let topHeight = (area.height - titleHeight) * CGFloat(columns.upper) / CGFloat(columns.upper + columns.lower)
        for (i, title) in MapTonePattern.headings.enumerated() {
            let box = CGRect(x: area.minX + CGFloat(i) * width, y: area.minY, width: width, height: area.height)
            let (head, body) = box.divided(atDistance: titleHeight, from: .minYEdge)
            if titleHeight > 0 { pen.text(title, in: head, caption: true) }
            if !columns.single[i].isEmpty && columns.yin[i].isEmpty && columns.yang[i].isEmpty {
                pen.shade(body)
                drawStack(columns.single[i], in: body, pen: pen)
            } else {
                let (top, bottom) = body.divided(atDistance: topHeight, from: .minYEdge)
                drawStack(columns.yin[i], in: top, pen: pen)
                drawStack(columns.yang[i], in: bottom, pen: pen)
            }
        }
    }

    private func drawStack(_ items: [Cell], in box: CGRect, pen: MapTonePen, qualified: Bool = true) {
        guard !items.isEmpty else {
            pen.text("—", in: box, color: .tertiaryLabel)
            return
        }
        let h = min(unit * Self.rowUnits(style), box.height / CGFloat(items.count))
        let y = box.midY - CGFloat(items.count) * h / 2
        for (i, cell) in items.enumerated() {
            var area = CGRect(x: box.minX, y: y + CGFloat(i) * h, width: box.width, height: h)
            let ink = pattern.ink(cell)
            if qualified && pattern.options.showLabels && !cell.qualifier.isEmpty {
                let (prefix, rest) = area.divided(atDistance: unit * 0.9, from: .minXEdge)
                pen.text(cell.qualifier, in: prefix, color: ink, caption: true)
                area = rest
            }
            let numeric = style != .curves || cell.levels.isEmpty
            if style != .numbers && !cell.levels.isEmpty {
                let (line, rest) = area.divided(atDistance: numeric ? area.height * 0.5 : area.height, from: .minYEdge)
                pen.line(cell, in: line.insetBy(dx: line.width * 0.14, dy: line.height * 0.16), color: ink)
                area = rest
            }
            if numeric { pen.text(cell.value, in: area, color: ink) }
        }
    }

    private func drawList(_ items: [Cell], in area: CGRect, pen: MapTonePen) {
        guard !items.isEmpty else { return }
        let width = area.width / (items.count == 1 ? 1 : 2)
        let height = area.height / CGFloat((items.count + 1) / 2)
        for (i, cell) in items.enumerated() {
            var box = CGRect(x: area.minX + CGFloat(i % 2) * width, y: area.minY + CGFloat(i / 2) * height,
                             width: width, height: height)
            let color = pattern.ink(cell)
            if pattern.options.showLabels {
                let (label, rest) = box.divided(atDistance: box.width * 0.55, from: .minXEdge)
                pen.text(cell.label, in: label, color: color, caption: true)
                box = rest
            }
            if pattern.options.showValues || cell.levels.isEmpty {
                pen.text(cell.value, in: box, color: color)
            } else {
                pen.line(cell, in: box.insetBy(dx: box.width * 0.18, dy: box.height * 0.2), color: color)
            }
        }
    }
}
