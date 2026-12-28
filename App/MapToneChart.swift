import SwiftUI
import UIKit

// The large chart and all map annotations share a five-level coordinate system.
struct MapTonePen {
    typealias Cell = MapTonePattern.Cell
    private let context: CGContext
    private let pattern: MapTonePattern
    private let captionFont: UIFont
    private let numberFont: UIFont

    init(_ context: CGContext, pattern: MapTonePattern, size: CGFloat) {
        self.context = context
        self.pattern = pattern
        captionFont = .systemFont(ofSize: size * 0.85, weight: .medium)
        numberFont = .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
    }

    func text(_ value: String, in box: CGRect, color: UIColor? = nil, caption: Bool = false) {
        guard !value.isEmpty, box.width > 1, box.height > 1 else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: caption ? captionFont : numberFont,
            .foregroundColor: color ?? (caption ? UIColor.secondaryLabel : UIColor.label)
        ]
        let extent = (value as NSString).size(withAttributes: attrs)
        let scale = min(1, (box.width - 1) / max(1, extent.width), box.height / max(1, extent.height))
        context.saveGState()
        context.translateBy(x: box.midX, y: box.midY)
        context.scaleBy(x: scale, y: scale)
        (value as NSString).draw(at: CGPoint(x: -extent.width / 2, y: -extent.height / 2), withAttributes: attrs)
        context.restoreGState()
    }

    func shade(_ box: CGRect) {
        UIColor.tertiarySystemFill.setFill()
        UIBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), cornerRadius: 4).fill()
    }

    func line(_ item: Cell, in rect: CGRect, color: UIColor, width: CGFloat = 1.5, dash: [CGFloat] = []) {
        guard !item.levels.isEmpty else { return }
        context.setStrokeColor(color.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(width)
        context.setLineDash(phase: 0, lengths: dash)
        context.addPath(MapTone.path(item.levels, in: rect))
        context.strokePath()
    }

    func chart(_ items: [Cell], in box: CGRect, numbered: Bool) {
        let gutter = numbered ? captionFont.pointSize + 2 : 0
        let (axis, graph) = box.divided(atDistance: gutter, from: .minXEdge)
        let labelHeight = min(captionFont.lineHeight, box.height / 5)
        let plot = graph.insetBy(dx: 4, dy: max(3, labelHeight / 2))
        guard plot.width > 0, plot.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(UIColor.separator.cgColor)
        context.setLineWidth(0.5)
        for level in 1...5 {
            let y = plot.maxY - plot.height * CGFloat(level - 1) / 4
            if numbered {
                let rect = CGRect(x: axis.minX, y: y - labelHeight / 2, width: gutter, height: labelHeight)
                text(String(level), in: rect, caption: true)
            }
            context.move(to: CGPoint(x: plot.minX, y: y))
            context.addLine(to: CGPoint(x: plot.maxX, y: y))
        }
        context.strokePath()

        let selected = pattern.highlight
        let thick: CGFloat = box.height > 100 ? 2.4 : 1.55
        var seen = Set<[Int]>()
        // Keep the first contour solid when two classes have identical values.
        // Draw the other class in dashes on top, without changing its height.
        for item in items where !item.levels.isEmpty && (selected.isEmpty || item.name != selected) {
            let color = pattern.ink(item)
            let duplicate = !seen.insert(item.levels).inserted
            let dash: [CGFloat] = duplicate ? [4, 5] : []
            let alpha: CGFloat = selected.isEmpty ? 0.9 : 0.18
            line(item, in: plot, color: color.withAlphaComponent(alpha), width: thick, dash: dash)
        }
        if !selected.isEmpty {
            for item in items where item.name == selected && item.levels.count > 1 {
                let color = pattern.ink(item)
                line(item, in: plot, color: color, width: thick * 1.35)
                context.setFillColor(color.cgColor)
                for (i, level) in item.levels.enumerated() {
                    let x = plot.minX + plot.width * CGFloat(i) / CGFloat(item.levels.count - 1)
                    let y = plot.maxY - plot.height * CGFloat(level - 1) / 4
                    context.fillEllipse(in: CGRect(x: x - thick, y: y - thick, width: thick * 2, height: thick * 2))
                }
            }
        }
    }
}

struct MapToneChartView: UIViewRepresentable {
    let pattern: MapTonePattern

    final class Chart: UIView {
        var pattern: MapTonePattern?
        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            contentMode = .redraw
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Chart, _: UITraitCollection) in
                view.setNeedsDisplay()
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func draw(_ rect: CGRect) {
            guard let pattern, let context = UIGraphicsGetCurrentContext() else { return }
            let pen = MapTonePen(context, pattern: pattern, size: 15)
            pen.chart(pattern.visibleTones, in: bounds, numbered: true)
        }
    }

    func makeUIView(context: Context) -> Chart { Chart(frame: .zero) }

    func updateUIView(_ view: Chart, context: Context) {
        guard pattern != view.pattern else { return }
        view.pattern = pattern
        view.setNeedsDisplay()
    }
}
