import UIKit

enum MapToneStyle: String, CaseIterable, Codable {
    case numbers = "調值", curves = "調線", both = "兩者"
}

// A grid is a projection of the source inventory, never a reconstruction from pitch.
struct MapTonePattern: Codable, Equatable {
    struct Cell: Codable, Equatable {
        enum Row: Codable { case yin, yang, single }
        let row: Row
        let column: Int
        let pitch: String
        let levels: [Int]
        init(_ row: Row, _ column: Int, _ pitch: String) {
            self.row = row
            self.column = column
            self.pitch = pitch
            levels = MapTone.levels(pitch)
        }
    }
    static let headings = ["平", "上", "去", "入"]
    let cells: [Cell]
    let extraCount: Int
    let summary: String
    var style: MapToneStyle = .both

    init(_ tones: [MapTone]) {
        summary = tones.map {
            ($0.name.isEmpty ? $0.id : $0.name) + " " + ($0.pitch.isEmpty ? "—" : $0.pitch)
        }.joined(separator: " · ")
        let groups = Dictionary(grouping: tones, by: \.name)
        var grid = [Cell]()
        for (column, heading) in Self.headings.enumerated() {
            let yin = groups["陰" + heading]?.first
            let yang = groups["陽" + heading]?.first
            if yin == nil, yang == nil, let single = groups[heading]?.first {
                grid.append(Cell(.single, column, single.pitch))
            } else {
                if let yin { grid.append(Cell(.yin, column, yin.pitch)) }
                if let yang { grid.append(Cell(.yang, column, yang.pitch)) }
            }
        }
        cells = grid
        // When nothing maps to the four columns, show the original labels directly.
        extraCount = grid.isEmpty ? 0 : tones.count - grid.count
    }
}

// Shared by the annotation's geometry and its drawing code. No per-cell views.
struct MapToneGrid {
    let pattern: MapTonePattern
    let style: MapToneStyle
    let fontSize: CGFloat
    let size: CGSize

    init(pattern: MapTonePattern, fontSize: CGFloat, compact: Bool) {
        self.pattern = pattern
        style = compact ? .numbers : pattern.style
        let unit = min(18, max(10, fontSize * 0.8)) * (compact ? 0.85 : 1)
        self.fontSize = unit
        size = CGSize(width: ceil(unit * (compact ? 9 : 10.5)),
                      height: ceil(unit * (style == .both ? 5.8 : 4.1)))
    }

    static let yin = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.39, green: 0.94, blue: 0.9, alpha: 1)
        : UIColor(red: 0, green: 0.38, blue: 0.39, alpha: 1) }
    static let yang = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 1, green: 0.77, blue: 0.46, alpha: 1)
        : UIColor(red: 0.6, green: 0.27, blue: 0, alpha: 1) }

    func draw(in context: CGContext, bounds: CGRect) {
        let area = bounds.insetBy(dx: 3, dy: 2)
        let width = area.width / 4
        let headerHeight = fontSize * 1.15
        let height = (area.height - headerHeight) / 2
        let label = UIFont.systemFont(ofSize: fontSize * 0.84, weight: .medium)
        let number = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
        func text(_ string: String, _ font: UIFont, _ color: UIColor, in box: CGRect) {
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (string as NSString).size(withAttributes: attrs)
            let scale = min(1, (box.width - 1) / max(1, size.width))
            context.saveGState()
            context.translateBy(x: box.midX, y: box.midY)
            context.scaleBy(x: scale, y: scale)
            (string as NSString).draw(at: CGPoint(x: -size.width / 2, y: -size.height / 2), withAttributes: attrs)
            context.restoreGState()
        }

        for (column, name) in MapTonePattern.headings.enumerated() {
            let x = area.minX + width * CGFloat(column)
            let header = CGRect(x: x, y: area.minY, width: width, height: headerHeight)
            text(name, label, .secondaryLabel, in: header)
            let top = CGRect(x: x, y: header.maxY, width: width, height: height)
            let bottom = top.offsetBy(dx: 0, dy: height)
            let cells = pattern.cells.filter { $0.column == column }
            if cells.isEmpty || cells.first?.row != .single {
                if !cells.contains(where: { $0.row == .yin }) { text("—", label, .tertiaryLabel, in: top) }
                if !cells.contains(where: { $0.row == .yang }) { text("—", label, .tertiaryLabel, in: bottom) }
            }
            for cell in cells {
                let color: UIColor
                let box: CGRect
                switch cell.row {
                case .yin: color = Self.yin; box = top
                case .yang: color = Self.yang; box = bottom
                case .single:
                    color = .label
                    box = top.offsetBy(dx: 0, dy: height / 2)
                    UIColor.tertiarySystemFill.setFill()
                    UIBezierPath(roundedRect: top.union(bottom).insetBy(dx: 1, dy: 1), cornerRadius: 4).fill()
                }
                guard style != .numbers, !cell.levels.isEmpty else {
                    text(cell.pitch.isEmpty ? "—" : cell.pitch, number, color, in: box)
                    continue
                }
                let curveHeight = style == .both ? height * 0.48 : height
                let curve = CGRect(x: x, y: box.minY, width: width, height: curveHeight)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.setLineWidth(1.5)
                context.setStrokeColor(color.cgColor)
                context.addPath(MapTone.path(cell.levels, in: curve.insetBy(dx: width * 0.17, dy: 2)))
                context.strokePath()
                if style == .both {
                    text(cell.pitch, number, color, in: CGRect(x: x, y: curve.maxY, width: width, height: height - curveHeight))
                }
            }
        }
    }
}
