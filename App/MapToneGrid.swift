import CoreText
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
            var matches = cells.filter { $0.category == highlight }
            for item in extras where item.category == highlight { matches.append(item) }
            return matches
        }
        // A second reading in a primary class must survive the extras toggle.
        guard !extras.isEmpty else { return cells }
        if options.showExtras { return cells + extras }
        var visible = cells
        for item in extras where item.column >= 0 { visible.append(item) }
        return visible
    }

    // At regional zoom the map needs only the count, not an array of cells.
    var gridCount: Int {
        if options.showExtras { return cells.count + extras.count }
        return extras.reduce(cells.count) { $0 + ($1.column >= 0 ? 1 : 0) }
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
                let i = item.column
                switch item.row {
                case .yin:
                    yin[i].append(item)
                    upper = max(upper, yin[i].count)
                case .yang:
                    yang[i].append(item)
                    lower = max(lower, yang[i].count)
                case .single:
                    single[i].append(item)
                }
            }
            // Plain entries that coexist with split classes go in the footer
            // and should not add blank rows to the primary grid.
            for i in single.indices where yin[i].isEmpty && yang[i].isEmpty {
                lower = max(lower, single[i].count - upper)
            }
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
            layout = .count(pattern.gridCount)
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
            case .category:
                layout = .category(items)
                let title = labels && scale == .full
                width = title ? max(3.8, min(8, CGFloat(pattern.highlight.count))) : 3.25
                if items.contains(where: { $0.value.count > 4 }) { width = max(width, 5.5) }
                height = (title ? header : 0) + row * CGFloat(max(1, items.count))
            case .grid:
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
        let oldTextMatrix = context.textMatrix
        context.saveGState()
        defer {
            context.textMatrix = oldTextMatrix
            context.restoreGState()
        }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(1.5)
        let area = bounds.insetBy(dx: 3, dy: 2)
        let pen = MapTonePen(context, size: unit)
        switch layout {
        case .count(let count):
            pen.text(count == 0 ? "—" : String(count), in: area)
        case let .table(columns, foot):
            let tableHeight = area.height - Self.listUnits(foot.count) * unit
            let (grid, footer) = area.divided(atDistance: tableHeight, from: .minYEdge)
            drawTable(columns, in: grid, pen: pen)
            drawList(foot, in: footer, pen: pen)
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

// Hundreds of neighbouring labels share the same few digits, category names
// and font sizes. Cache shaped text, never colours or a bitmap of the map.
private final class ToneGridText {
    private static let cache: NSCache<NSNumber, ToneGridText> = {
        let result = NSCache<NSNumber, ToneGridText>()
        result.countLimit = 4
        return result
    }()
    private final class Label {
        let line: CTLine
        let width, height: CGFloat
        let baseline: CGPoint

        init(_ text: String, font: UIFont) {
            let value = NSAttributedString(string: text, attributes: [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
            ])
            let shaped = CTLineCreateWithAttributedString(value as CFAttributedString)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let extent = CGFloat(CTLineGetTypographicBounds(shaped, &ascent, &descent, nil))
            line = shaped
            width = max(1, extent)
            height = max(1, ascent + descent)
            baseline = CGPoint(x: -extent / 2, y: (descent - ascent) / 2)
        }
    }

    private let captionFont, numberFont: UIFont
    private let captions = NSCache<NSString, Label>()
    private let numbers = NSCache<NSString, Label>()

    private init(size: CGFloat) {
        captionFont = .systemFont(ofSize: size * 0.85, weight: .medium)
        numberFont = .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        captions.countLimit = 128
        numbers.countLimit = 192
    }

    static func forSize(_ size: CGFloat) -> ToneGridText {
        let key = NSNumber(value: Double(size))
        if let existing = cache.object(forKey: key) { return existing }
        let created = ToneGridText(size: size)
        cache.setObject(created, forKey: key)
        return created
    }

    func draw(_ text: String, in box: CGRect, context: CGContext, color: UIColor, caption: Bool) {
        guard !text.isEmpty, box.width > 1, box.height > 1 else { return }
        let cache = caption ? captions : numbers
        let key = text as NSString
        let label: Label
        if let cached = cache.object(forKey: key) {
            label = cached
        } else {
            label = Label(text, font: caption ? captionFont : numberFont)
            if key.length <= 64 { cache.setObject(label, forKey: key) }
        }
        let scale = min(1, (box.width - 1) / label.width, box.height / label.height)
        context.saveGState()
        context.translateBy(x: box.midX, y: box.midY)
        context.scaleBy(x: scale, y: -scale)
        context.textMatrix = .identity
        context.textPosition = label.baseline
        context.setFillColor(color.cgColor)
        CTLineDraw(label.line, context)
        context.restoreGState()
    }
}

private struct MapTonePen {
    private let context: CGContext
    private let labels: ToneGridText

    init(_ context: CGContext, size: CGFloat) {
        self.context = context
        labels = ToneGridText.forSize(size)
    }

    func text(_ value: String, in box: CGRect, color: UIColor? = nil, caption: Bool = false) {
        labels.draw(value, in: box, context: context, color: color ?? (caption ? .secondaryLabel : .label), caption: caption)
    }

    func shade(_ box: CGRect) {
        UIColor.tertiarySystemFill.setFill()
        UIBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), cornerRadius: 4).fill()
    }

    func line(_ item: MapTonePattern.Cell, in rect: CGRect, color: UIColor) {
        guard item.levels.count >= 2 else { return }
        context.setStrokeColor(color.cgColor)
        let step = rect.width / CGFloat(item.levels.count - 1)
        let height = rect.height / 4
        for (i, level) in item.levels.enumerated() {
            let p = CGPoint(x: rect.minX + CGFloat(i) * step, y: rect.maxY - CGFloat(level - 1) * height)
            if i == 0 { context.move(to: p) } else { context.addLine(to: p) }
        }
        context.strokePath()
    }
}
