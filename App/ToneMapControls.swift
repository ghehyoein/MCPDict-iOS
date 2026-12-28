import SwiftUI

struct ToneMapDisplay: Equatable {
    var mode: MapToneMode = .grid
    var focus = ""

    func selection(in categories: [String]) -> String {
        guard mode != .grid else { return "" }
        if !focus.isEmpty, categories.contains(focus) { return focus }
        guard mode == .category else { return "" }
        return categories.contains("陰平") ? "陰平" : categories.first ?? ""
    }

    static func migrate(_ defaults: UserDefaults) {
        if defaults.string(forKey: "mapCharacterNotes") == "隱藏" {
            defaults.set(MapNoteMode.onTap.rawValue, forKey: "mapCharacterNotes")
        }
        let oldKey = "mapTonePatternStyle"
        if let old = defaults.string(forKey: oldKey) {
            if defaults.object(forKey: MapToneOptions.key) == nil {
                var options = MapToneOptions()
                options.showCurves = old != "調值"
                options.showValues = old != "調線"
                defaults.set(options.encoded, forKey: MapToneOptions.key)
            }
            defaults.removeObject(forKey: oldKey)
        }
    }
}

struct ToneMapSettings: View {
    @State private var options: MapToneOptions
    @Binding private var storage: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var appearance

    init(storage: Binding<String>) {
        _storage = storage
        _options = State(initialValue: MapToneOptions.load(storage.wrappedValue))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(ui("顯示")) {
                    Toggle(ui("顯示調值"), isOn: $options.showValues)
                        .disabled(!options.showCurves)
                    Toggle(ui("顯示調線"), isOn: $options.showCurves)
                        .disabled(!options.showValues)
                    Toggle(ui("顯示調類名稱"), isOn: $options.showLabels)
                    Toggle(ui("顯示語言點名稱"), isOn: $options.showNames)
                    Toggle(ui("顯示其他調類"), isOn: $options.showExtras)
                    Toggle(ui("自動適應地圖縮放"), isOn: $options.autoScale)
                        .accessibilityIdentifier("toneAutoScale")
                    VStack(alignment: .leading) {
                        HStack {
                            Text(ui("聲調格局字號"))
                            Spacer()
                            Text("55   31   213").monospacedDigit()
                                .font(.system(size: CGFloat(options.fontSize), weight: .medium))
                        }
                        Slider(value: $options.fontSize, in: 5...25)
                            .accessibilityLabel(ui("聲調格局字號"))
                    }
                }
                Section(ui("陰陽配色")) {
                    swatch("陰調", options.yin) { options.yinHex = $0 }
                    swatch("陽調", options.yang) { options.yangHex = $0 }
                }
                Section(ui("調型配色")) {
                    Toggle(ui("按調型配色"), isOn: $options.colorByContour)
                    if options.colorByContour {
                        ForEach(MapContour.allCases, id: \.self) { contour in
                            swatch(contour.rawValue, options.color(contour)) {
                                options.contourHex[contour.rawValue] = $0
                            }
                        }
                    }
                }
                Button(ui("恢復默認")) { options = MapToneOptions() }
            }
            .appPageStyle().navigationTitle(ui("聲調格局")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ui("完成")) { dismiss() }.accessibilityIdentifier("toneSettingsDone")
                }
            }
        }
        // Commit once on dismissal, including an interactive swipe. Rebuilding
        // thousands of labels is unnecessary while adjusting the preview.
        .onDisappear {
            if MapToneOptions.load(storage) != options { storage = options.encoded }
        }
    }

    private func swatch(_ title: String, _ color: UIColor, save: @escaping (String) -> Void) -> some View {
        let traits = UITraitCollection(userInterfaceStyle: appearance == .dark ? .dark : .light)
        let resolved = color.resolvedColor(with: traits)
        return NavigationLink {
            AnalysisColorEditor(initial: hex(resolved), save: save)
        } label: {
            HStack {
                Text(ui(title))
                Spacer()
                AnalysisColorSwatch(hex: hex(resolved))
            }
        }
    }
    private func hex(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

struct ToneMapStrip: View {
    let categories: [String]
    let current: String
    let allowAll: Bool
    let select: (String) -> Void
    let open: () -> Void

    private func target(_ name: String) -> String {
        name.isEmpty ? "mapCategory-all" : "mapCategory-name-" + name
    }

    var body: some View {
        HStack(spacing: 4) {
            if categories.isEmpty {
                Text(ui("未標註")).font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 5) {
                            ForEach(allowAll ? [""] + categories : categories, id: \.self) { name in
                                let active = current == name
                                Button { select(name) } label: {
                                    Text(name.isEmpty ? ui("全部") : name).font(.subheadline)
                                        .padding(.horizontal, 11).frame(minHeight: 32)
                                        .foregroundStyle(active ? AppAccent.color : Color.primary)
                                        .background(active ? AppAccent.color.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                                                    in: RoundedRectangle(cornerRadius: 12))
                                        .frame(minHeight: 42).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                                .accessibilityIdentifier(name.isEmpty ? "mapCategoryAll" : "mapCategory-" + name)
                                .id(target(name))
                            }
                        }.padding(.leading)
                    }.frame(height: 44)
                    // The default choice is already visible. Avoid asking the scroll
                    // view to re-layout while it is being inserted by the picker.
                    .task(id: current) {
                        guard !current.isEmpty, current != categories.first else { return }
                        await Task.yield()
                        if !Task.isCancelled { proxy.scrollTo(target(current), anchor: .center) }
                    }
                    .onChange(of: current) { _, value in
                        if value.isEmpty || value == categories.first {
                            proxy.scrollTo(target(value), anchor: .leading)
                        }
                    }
                }
                Button(action: open) {
                    Image(systemName: "list.bullet").frame(width: 42, height: 42).contentShape(Rectangle())
                }.accessibilityLabel(ui("按調類比較")).accessibilityIdentifier("mapCompareClasses")
            }
        }.padding(.trailing, 6)
    }
}

struct ToneMapLegend: View {
    let mode: MapToneMode
    let options: MapToneOptions
    var body: some View {
        if mode == .category && options.colorByContour {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(MapContour.allCases, id: \.self) { item in
                        HStack(spacing: 4) {
                            Circle().fill(Color(uiColor: options.color(item))).frame(width: 8, height: 8)
                            Text(ui(item.rawValue))
                        }
                    }
                }.font(.caption).padding(.horizontal)
            }.fixedSize(horizontal: false, vertical: true)
        } else if mode != .category {
            HStack(spacing: 10) {
                Text(ui(mode == .grid ? "上排陰" : "陰調")).foregroundStyle(Color(uiColor: options.yin))
                Text(ui(mode == .grid ? "下排陽" : "陽調")).foregroundStyle(Color(uiColor: options.yang))
                if mode == .grid { Text(ui("居中未分陰陽")) }
                if mode == .chart { Text(ui("點選調類以突出調線")) }
            }.font(.caption).lineLimit(1).minimumScaleFactor(0.72).padding(.horizontal, 8)
        }
    }
}

/// The map remains interactive above the panel, including when adding a point.
struct ToneComparisonDock<Content: View>: View {
    let content: Content
    @Environment(\.horizontalSizeClass) private var layout
    @State private var fraction: CGFloat = 0.45
    @GestureState private var drag: CGFloat = 0
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let side = layout == .regular && geometry.size.width >= 700
            let minHeight = min(height, 86)
            let maxHeight = max(minHeight, height * 0.83)
            let current = min(maxHeight, max(minHeight, fraction * height - drag))
            VStack(spacing: 0) {
                if !side {
                    Capsule().fill(Color.secondary.opacity(0.5)).frame(width: 38, height: 5)
                        .frame(maxWidth: .infinity).frame(height: 24).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                            .updating($drag) { value, state, _ in state = value.translation.height }
                            .onEnded { value in
                                let target = fraction * height - value.predictedEndTranslation.height
                                let clamped = min(maxHeight, max(minHeight, target))
                                fraction = clamped / max(1, height)
                            })
                        .onTapGesture { fraction = fraction < 0.4 ? 0.55 : minHeight / max(1, height) }
                        .accessibilityLabel(ui("調整對照表高度"))
                        .accessibilityAdjustableAction { direction in
                            fraction = min(0.83, max(minHeight / max(1, height), fraction + (direction == .increment ? 0.15 : -0.15)))
                        }
                }
                content
            }
            .frame(width: side ? min(510, geometry.size.width * 0.46) : geometry.size.width,
                   height: side ? height : current, alignment: .top)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.18), radius: 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
    }
}
