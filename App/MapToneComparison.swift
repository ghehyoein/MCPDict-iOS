import SwiftUI

/// Align named categories using the same register rules as the map.
/// Empty labels stay local to their point, even if two source IDs match.
struct MapToneComparisonTable {
    enum Key: Hashable {
        case named(String)
        case local(point: String, code: String)

        var name: String? {
            if case let .named(name) = self { return name }
            return nil
        }
        var label: String {
            switch self {
            case let .named(name): return name
            case let .local(_, code): return "#" + code
            }
        }
    }

    struct Row: Identifiable {
        let id: Key
        let count: Int
        let register: MapTonePattern.Cell.Row

        func height(cell: CGFloat, line: CGFloat, characters: Int) -> CGFloat {
            let lines = (id.label.count + characters - 1) / characters
            return max(CGFloat(count) * cell, CGFloat(lines) * line + 8)
        }
    }

    struct Column: Identifiable {
        let table: TablePackage
        let values: [Key: [String]]
        var id: String { table.name }
    }

    let columns: [Column]
    let rows: [Row]
    let pinned: String?

    init(names: [String], reference: String?, tables: [String: TablePackage]) {
        var seen = Set<String>()
        let other = MapTonePattern.headings.count * 3
        var buckets = Array(repeating: [Key](), count: other + 1)
        var registers = [Key: MapTonePattern.Cell.Row]()
        var counts = [Key: Int]()
        var ordered = [Column]()
        for point in names where seen.insert(point).inserted {
            guard let table = tables[point] else { continue }
            var inventory = [Key: [String]]()
            for tone in MapTone.inventory(table) {
                let slot = MapTonePattern.Cell.slot(for: tone)
                let key: Key = slot.category.isEmpty ? .local(point: point, code: tone.id) : .named(slot.category)
                if counts[key] == nil {
                    registers[key] = slot.row
                    let bucket = slot.column < 0 ? other : slot.column * 3 + slot.row.rawValue
                    if bucket != other && slot.qualifier.isEmpty {
                        buckets[bucket].insert(key, at: 0)
                    } else {
                        buckets[bucket].append(key)
                    }
                } else if registers[key] != slot.row {
                    // A local label can span registers across tables.
                    registers[key] = .single
                }
                inventory[key, default: []].append(tone.pitch)
                counts[key] = max(counts[key] ?? 0, inventory[key]?.count ?? 0)
            }
            ordered.append(Column(table: table, values: inventory))
        }
        if let reference, let i = ordered.firstIndex(where: { $0.id == reference }) {
            let column = ordered.remove(at: i)
            ordered.insert(column, at: 0)
            pinned = reference
        } else {
            pinned = nil
        }
        columns = ordered
        rows = buckets.flatMap { $0 }.map { key in
            Row(id: key, count: counts[key] ?? 1, register: registers[key] ?? .single)
        }
    }

    func csv() -> String {
        var data = [[ui("調類")] + columns.map(\.id)]
        let unspecified = ui("未標註")
        for row in rows {
            let values = columns.map { col -> String in
                guard let values = col.values[row.id] else { return "" }
                return values.map { $0.isEmpty ? unspecified : $0 }.joined(separator: " / ")
            }
            data.append([row.id.label] + values)
        }
        for key in ["字表來源", "參考文獻"] {
            let values = columns.map { col -> String in
                let fallback = key == "字表來源" ? col.table.source : ""
                let value = col.table.metadata?[key] ?? fallback
                return value == "null" ? "" : MetadataText.plain(value)
            }
            if values.contains(where: { !$0.isEmpty }) { data.append([ui(key)] + values) }
        }
        return EvolutionExportDocument.encode(data)
    }
}

struct MapToneComparison: View {
    @Binding var names: [String]
    @Binding var reference: String?
    let tables: [String: TablePackage]
    let selectedCategory: String?
    let showCategory: (String) -> Void
    let close: () -> Void

    @AppStorage(MapToneOptions.key) private var raw = ""
    @State private var detail: TablePackage?
    @State private var exporting = false
    @State private var exportName = ""
    @State private var exportData = Data()
    @State private var preparing = false
    @State private var failure: String?
    @ScaledMetric(relativeTo: .subheadline) private var unit: CGFloat = 16

    private typealias Table = MapToneComparisonTable
    private var columnWidth: CGFloat { min(128, max(94, unit * 6.5)) }
    private var categoryWidth: CGFloat { min(90, max(64, unit * 4.25)) }
    private var cellHeight: CGFloat { min(78, max(48, unit * 3.15)) }
    private var headerHeight: CGFloat { min(72, max(46, unit * 3)) }
    private func rowHeight(_ row: Table.Row) -> CGFloat {
        row.height(cell: cellHeight, line: min(30, unit * 1.25), characters: 3)
    }

    var body: some View {
        let table = Table(names: names, reference: reference, tables: tables)
        let options = MapToneOptions.load(raw)
        VStack(spacing: 0) {
            toolbar(table, options: options)
            if table.columns.isEmpty {
                Label(ui("點按地圖上的語言點加入對照"), systemImage: "mappin.and.ellipse")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                grid(table, options: options)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $detail) { TableInfoView(table: $0) }
        .exportShareSheet(isPresented: $exporting, filename: exportName, data: { exportData },
                          onError: { failure = $0.localizedDescription })
        .onChange(of: exporting) { _, showing in if !showing { exportData = Data() } }
        .alert(ui("提示"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(ui("好")) { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func toolbar(_ table: Table, options: MapToneOptions) -> some View {
        HStack(spacing: 8) {
            Text(ui("對照")).font(.headline)
            Text(String(table.columns.count)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if preparing {
                ProgressView().controlSize(.small).frame(width: 40)
            } else {
                Menu {
                    Button(ui("匯出 CSV"), systemImage: "tablecells") { export(table, image: false, options: options) }
                        .accessibilityIdentifier("mapComparisonCSV")
                    Button(ui("匯出圖片"), systemImage: "photo") { export(table, image: true, options: options) }
                        .accessibilityIdentifier("mapComparisonPNG")
                } label: {
                    Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                }
                .disabled(table.rows.isEmpty || exporting)
                .accessibilityLabel(ui("匯出 CSV") + " / " + ui("匯出圖片"))
                .accessibilityIdentifier("mapComparisonExport")
            }
            Button(action: close) {
                Image(systemName: "xmark.circle.fill").font(.title2).symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary).frame(width: 44, height: 44)
            }
            .accessibilityLabel(ui("關閉"))
            .accessibilityIdentifier("mapComparisonClose")
        }.padding(.leading, 16).padding(.trailing, 6)
    }

    // A single vertical scroll keeps rows aligned even if one point has
    // multiple values. Only the unpinned location columns scroll horizontally.
    private func grid(_ table: Table, options: MapToneOptions) -> some View {
        let movable = table.columns.dropFirst(table.pinned == nil ? 0 : 1)
        return ScrollView(.vertical) {
            HStack(alignment: .top, spacing: 0) {
                labels(table)
                if let first = table.columns.first, table.pinned != nil {
                    column(first, in: table, options: options, pinned: true)
                        .background(AppAccent.color.opacity(0.065))
                }
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 0) {
                            ForEach(movable) { item in
                                column(item, in: table, options: options, pinned: false).id(item.id)
                            }
                        }
                    }
                    .onChange(of: names.count) { old, new in
                        if new > old, let last = movable.last { proxy.scrollTo(last.id, anchor: .trailing) }
                    }
                }
            }
        }
        .coordinateSpace(name: "mapComparisonRows")
        .scrollBounceBehavior(.basedOnSize)
    }

    private func labels(_ table: Table) -> some View {
        VStack(spacing: 0) {
            header(Text(ui("調類")).foregroundStyle(.secondary))
            ForEach(table.rows) { row in
                let key = row.id
                Button {
                    if let category = key.name { showCategory(category) }
                } label: {
                    Text(key.label)
                        .font(.subheadline.weight(.medium)).minimumScaleFactor(0.65)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(key.name == nil ? Color.secondary : AppAccent.color)
                        .frame(maxWidth: .infinity).frame(height: rowHeight(row))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(key.name == nil)
                .accessibilityAddTraits(selectedCategory != nil && key.name == selectedCategory ? .isSelected : [])
                .accessibilityIdentifier("mapComparisonCategory-" + key.label)
                .background(rowBackground(key))
                .overlay(alignment: .bottom) { Divider() }
            }
        }.frame(width: categoryWidth)
    }

    private func column(_ item: Table.Column, in table: Table, options: MapToneOptions, pinned: Bool) -> some View {
        VStack(spacing: 0) {
            header(locationMenu(item, table: table, pinned: pinned))
            if table.rows.isEmpty {
                Text(ui("未標註")).font(.caption).foregroundStyle(.secondary).frame(height: cellHeight)
            }
            ForEach(table.rows) { row in
                cell(item.values[row.id], color: Color(uiColor: Self.curveColor(row, options: options)))
                    .frame(maxWidth: .infinity).frame(height: rowHeight(row))
                    .background(rowBackground(row.id))
                    .overlay(alignment: .bottom) { Divider() }
            }
        }.frame(width: columnWidth)
    }

    private func rowBackground(_ key: Table.Key) -> Color {
        selectedCategory != nil && key.name == selectedCategory ? AppAccent.color.opacity(0.12) : .clear
    }

    private func header<Content: View>(_ content: Content) -> some View {
        content.font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity).frame(height: headerHeight)
            .background(Color(uiColor: AppTheme.inset))
            .visualEffect { view, geometry in
                view.offset(y: max(0, -geometry.frame(in: .named("mapComparisonRows")).minY))
            }
            .zIndex(1)
    }

    private func locationMenu(_ item: Table.Column, table: Table, pinned: Bool) -> some View {
        let point = item.id
        let movable = table.columns.dropFirst(table.pinned == nil ? 0 : 1)
        return Menu {
            Button(ui(pinned ? "取消固定" : "固定為參照"), systemImage: pinned ? "pin.slash" : "pin") {
                reference = pinned ? nil : point
            }.accessibilityIdentifier("mapComparisonPin-" + point)
            if !pinned {
                Button(ui("向左移"), systemImage: "arrow.left") { move(point, by: -1, in: table) }
                    .disabled(movable.first?.id == point)
                Button(ui("向右移"), systemImage: "arrow.right") { move(point, by: 1, in: table) }
                    .disabled(movable.last?.id == point)
            }
            Button(ui("字表來源"), systemImage: "info.circle") { detail = item.table }
            Button(role: .destructive) {
                if pinned { reference = nil }
                names.removeAll { $0 == point }
            } label: { Label(ui("移出對照"), systemImage: "minus.circle") }
            .accessibilityIdentifier("mapComparisonRemove-" + point)
        } label: {
            HStack(spacing: 3) {
                if pinned { Image(systemName: "pin.fill").font(.caption2) }
                Text(point).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center)
                Image(systemName: "chevron.down").font(.caption2)
            }.padding(.horizontal, 3).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(point)
        .accessibilityIdentifier("mapComparisonColumn-" + point)
    }

    private func move(_ point: String, by delta: Int, in table: Table) {
        guard let i = table.columns.firstIndex(where: { $0.id == point }),
              table.columns.indices.contains(i + delta) else { return }
        let neighbor = table.columns[i + delta].id
        guard neighbor != reference, let from = names.firstIndex(of: point),
              let to = names.firstIndex(of: neighbor) else { return }
        names.swapAt(from, to)
    }

    @ViewBuilder private func cell(_ pitches: [String]?, color: Color) -> some View {
        if let pitches {
            VStack(spacing: 0) {
                ForEach(pitches.indices, id: \.self) { i in
                    let pitch = pitches[i]
                    let levels = MapTone.levels(pitch)
                    VStack(spacing: 2) {
                        if !levels.isEmpty {
                            Canvas { canvas, size in
                                let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 1.5)
                                for level in [1, 3, 5] {
                                    canvas.stroke(Path(MapTone.path([level, level], in: bounds)), with: .color(Color.secondary.opacity(0.24)), lineWidth: 0.65)
                                }
                                canvas.stroke(Path(MapTone.path(levels, in: bounds)), with: .color(color),
                                              style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            }.frame(width: 42, height: 18)
                        }
                        Text(pitch.isEmpty ? ui("未標註") : pitch)
                            .foregroundStyle(pitch.isEmpty ? Color.secondary : Color.primary)
                            .font(.footnote.monospacedDigit()).lineLimit(levels.isEmpty ? 2 : 1)
                            .minimumScaleFactor(0.65).textSelection(.enabled)
                    }
                    .frame(height: cellHeight)
                    .accessibilityElement(children: .combine)
                }
            }
        } else {
            Text("—").font(.subheadline).foregroundStyle(.tertiary)
        }
    }

    private static func curveColor(_ row: Table.Row, options: MapToneOptions) -> UIColor {
        switch row.register {
        case .yin: return options.yin
        case .yang: return options.yang
        case .single: return AppTheme.text
        }
    }

    private func export(_ table: Table, image: Bool, options: MapToneOptions) {
        guard !preparing, !exporting else { return }
        preparing = true
        let colors = table.rows.map { Self.curveColor($0, options: options).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)) }
        Task { @MainActor in
            defer { preparing = false }
            let data = await Task.detached(priority: .userInitiated) {
                image ? table.png(colors: colors) : Data(table.csv().utf8)
            }.value
            guard !data.isEmpty else { failure = ui("無法生成圖片"); return }
            exportData = data
            exportName = image ? "MCPDict-tones.png" : "MCPDict-tones.csv"
            exporting = true
        }
    }
}

extension MapToneComparisonTable {
    /// Draw from the source matrix, including off-screen columns, without
    /// rasterizing an arbitrarily large scrolling view on the main thread.
    func png(colors: [UIColor]) -> Data {
        guard !rows.isEmpty, !columns.isEmpty else { return Data() }
        let margin: CGFloat = 16
        let header: CGFloat = 50
        let valueHeight: CGFloat = 56
        let width: CGFloat = 128
        let labelWidth: CGFloat = 106
        let startY = margin + 40 + header
        let heights = rows.map { $0.height(cell: valueHeight, line: 19, characters: 6) }
        let total = heights.reduce(0, +)
        let size = CGSize(width: margin * 2 + labelWidth + CGFloat(columns.count) * width,
                          height: startY + total + margin)
        let format = UIGraphicsImageRendererFormat()
        format.preferredRange = .standard
        format.opaque = true
        format.scale = min(2, 8192 / max(size.width, size.height), sqrt(12_000_000 / (size.width * size.height)))
        let title = ui("聲調格局") + " · " + ui("對照")
        let unknown = ui("未標註")
        let ink = UIColor(white: 0.14, alpha: 1)
        let faint = UIColor(white: 0.47, alpha: 1)
        let heading = UIColor(red: 0.92, green: 0.94, blue: 0.90, alpha: 1)
        let border = UIColor(white: 0.87, alpha: 1)
        let bodyFont = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        let headingFont = UIFont.systemFont(ofSize: 14, weight: .semibold)
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        center.lineBreakMode = .byCharWrapping
        func label(_ value: String, at rect: CGRect, font: UIFont, color: UIColor) {
            let bounds = rect.insetBy(dx: 4, dy: 1)
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: center]
            let string = value as NSString
            var height = string.boundingRect(with: CGSize(width: bounds.width, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading],
                                             attributes: attributes, context: nil).height
            if height > bounds.height {
                attributes[.font] = font.withSize(max(8, font.pointSize * sqrt(bounds.height / height) * 0.92))
                height = string.boundingRect(with: CGSize(width: bounds.width, height: .greatestFiniteMagnitude),
                                              options: [.usesLineFragmentOrigin, .usesFontLeading],
                                              attributes: attributes, context: nil).height
            }
            let h = min(bounds.height, ceil(height))
            string.draw(in: CGRect(x: bounds.minX, y: bounds.midY - h / 2, width: bounds.width, height: h), withAttributes: attributes)
        }
        let image = UIGraphicsImageRenderer(size: size, format: format).image { output in
            let context = output.cgContext
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            let tableWidth = size.width - margin * 2
            (title as NSString).draw(at: CGPoint(x: margin, y: margin), withAttributes: [
                .font: UIFont.systemFont(ofSize: 19, weight: .semibold), .foregroundColor: ink
            ])
            let head = CGRect(x: margin, y: startY - header, width: tableWidth, height: header)
            context.setFillColor(heading.cgColor)
            context.fill(head)
            if pinned != nil {
                context.setFillColor(heading.withAlphaComponent(0.45).cgColor)
                context.fill(CGRect(x: margin + labelWidth, y: startY, width: width, height: total))
            }
            label(ui("調類"), at: CGRect(x: margin, y: head.minY, width: labelWidth, height: header), font: headingFont, color: ink)
            for (i, column) in columns.enumerated() {
                let box = CGRect(x: margin + labelWidth + CGFloat(i) * width, y: head.minY, width: width, height: header)
                label(column.id, at: box, font: headingFont, color: ink)
            }
            var y = startY
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for (i, row) in rows.enumerated() {
                let height = heights[i]
                let color = colors.indices.contains(i) ? colors[i] : ink
                label(row.id.label, at: CGRect(x: margin, y: y, width: labelWidth, height: height), font: headingFont, color: ink)
                for (j, column) in columns.enumerated() {
                    let rect = CGRect(x: margin + labelWidth + width * CGFloat(j), y: y, width: width, height: height)
                    guard let values = column.values[row.id] else {
                        label("—", at: rect, font: bodyFont, color: faint)
                        continue
                    }
                    let origin = rect.midY - CGFloat(values.count) * valueHeight / 2
                    for (k, pitch) in values.enumerated() {
                        var box = CGRect(x: rect.minX, y: origin + CGFloat(k) * valueHeight, width: width, height: valueHeight)
                        let levels = MapTone.levels(pitch)
                        if !levels.isEmpty {
                            let plot = CGRect(x: box.midX - 24, y: box.minY + 8, width: 48, height: 17)
                            context.setStrokeColor(border.cgColor)
                            context.setLineWidth(0.6)
                            for n in [1, 3, 5] { context.addPath(MapTone.path([n, n], in: plot)); context.strokePath() }
                            context.setStrokeColor(color.cgColor)
                            context.setLineWidth(2)
                            context.addPath(MapTone.path(levels, in: plot))
                            context.strokePath()
                            box.origin.y += 25
                            box.size.height -= 25
                        }
                        label(pitch.isEmpty ? unknown : pitch, at: box, font: bodyFont, color: pitch.isEmpty ? faint : ink)
                    }
                }
                y += height
                context.setFillColor(border.cgColor)
                context.fill(CGRect(x: margin, y: y - 0.5, width: tableWidth, height: 0.5))
            }
        }
        return image.pngData() ?? Data()
    }
}
