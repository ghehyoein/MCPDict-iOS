import SwiftUI

struct ToolsHomeView: View {
    @EnvironmentObject private var model: AppModel
    @ScaledMetric(relativeTo: .subheadline) private var tileWidth: CGFloat = 104

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 10)], spacing: 10) {
                    tile("猜方言", "location.circle") { GuessGameView(kind: .language) }
                    tile("猜字", "character.square") { GuessGameView(kind: .character) }
                    tile("辭典查詢", "book") {
                        DictionaryLookupSheet(initial: model.query) { text, language in
                            if let language {
                                model.languageSelection.kind = .language
                                model.selectLanguages([language])
                                LanguageSelectionCache().save([language], for: model.languageSelection.key)
                            }
                            model.dictionaryWords = false
                            model.mode = language == nil ? .character : .pronunciation
                            model.query = text
                            model.activeTab = 0
                            QueryHistory.record(text, mode: model.mode, namespace: "dictionary")
                            Task { await model.search() }
                        }
                    }.accessibilityIdentifier("dictionaryInputLookup")
                    tile("長文注音", "text.alignleft") { LongTextView() }
                    tile("韻書總覽", "books.vertical") { RimeOverview() }
                    tile("古今演化", "arrow.forward") { YindianToolsView(tool: .evolution) }
                    tile("方言→中古", "arrow.backward") { YindianToolsView(reverse: true) }
                    tile("多地對應", "point.3.connected.trianglepath.dotted") { AdditionalAnalysisView(kind: .correspondence) }
                    tile("單字音類", "square.grid.2x2") { AdditionalAnalysisView(kind: .soundClasses) }
                    tile("字音比較", "arrow.left.arrow.right") { YindianToolsView(tool: .compare) }
                    tile("語音分析", "waveform") { SpeechToolView() }
                }.padding(.horizontal, 16).padding(.vertical, 8)
            }
            .background(Color(uiColor: AppTheme.page))
            .navigationTitle(ui("工具"))
        }
    }

    private func tile<Destination: View>(_ title: String, _ icon: String,
                                         @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink { destination() } label: {
            VStack(spacing: 8) {
                Group {
                    if title == "猜字" {
                        Text("字").font(.system(size: 18, weight: .semibold, design: .serif))
                            .frame(width: 27, height: 27)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(lineWidth: 1.6))
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "questionmark.circle.fill").font(.caption.bold())
                                    .background(Color(uiColor: AppTheme.surface), in: Circle()).offset(x: 6, y: 4)
                            }
                    } else if title == "辭典查詢" {
                        Image(systemName: icon).font(.system(size: 25, weight: .medium))
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .bold))
                                    .padding(2).background(Color(uiColor: AppTheme.surface), in: Circle())
                                    .offset(x: 6, y: 5)
                            }
                    } else { Image(systemName: icon) }
                }
                    .font(.title2.weight(.medium))
                    .foregroundStyle(AppAccent.color)
                    .accessibilityHidden(true)
                Text(ui(title))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 88)
            .appPanelBackground(radius: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ui(title))
    }
}

struct AnalysisLegend: Identifiable {
    let title: String
    let color: String
    let names: Set<String>
    var id: String { title }
}
struct ToolMapResult: Identifiable {
    let id = UUID()
    let points: [DialectPoint]
    var legend: [AnalysisLegend] = []
}
enum BuiltinAnalysisTool: String {
    case evolution, compare
    var title: String { self == .evolution ? "古今演化" : "字音比較" }
}
struct ToolsComparisonMap: View {
    let points: [DialectPoint]
    @EnvironmentObject private var model: AppModel
    @State private var showHistory = true
    @State private var showIslands = true
    @State private var hiddenLegend = Set<String>()
    var filterableLegend = false
    var allowsRotation = false
    @State private var rotationError: String?
    private var flagFiltered: [DialectPoint] {
        var flags = LanguageFlags()
        flags.historyMode = showHistory ? .show : .hide
        flags.islandMode = showIslands ? .show : .hide
        return points.filter { point in (model.table(named: point.id) ?? model.table(named: point.name)).map { flags.matches($0) } ?? true }
    }
    var title = "字音比較"
    var legend: [AnalysisLegend] = []
    @Environment(\.dismiss) private var dismiss
    @State private var selected: DialectPoint?
    @AppStorage("baseMapStyle") private var style = "standard"
    var body: some View {
        let eligible = flagFiltered
        let names = Set(eligible.map(\.id))
        let active = legend.filter { !hiddenLegend.contains($0.id) }
        let visible = hiddenLegend.isEmpty ? eligible : eligible.compactMap { point -> DialectPoint? in
            let matches = active.filter { $0.names.contains(point.id) }
            guard !matches.isEmpty else { return nil }
            var styled = point
            styled.color = matches.map(\.color).joined(separator: ",")
            if !point.reading.isEmpty {
                styled.reading = matches.map(\.title).joined(separator: " / ")
                styled.voice?.ipa = styled.reading
            }
            return styled
        }
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Toggle(ui("歷史音"), isOn: $showHistory)
                    Toggle(ui("方言島"), isOn: $showIslands)
                    Text("\(visible.count)").monospacedDigit()
                }.padding()
                if !legend.isEmpty {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(legend) { item in
                                let label = HStack {
                                    Circle().fill(TableColors.color(item.color)).frame(width: 10, height: 10)
                                    Text(item.title + " (\(item.names.intersection(names).count))")
                                }
                                if filterableLegend {
                                    Button {
                                        if !hiddenLegend.insert(item.id).inserted { hiddenLegend.remove(item.id) }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: hiddenLegend.contains(item.id) ? "square" : "checkmark.square.fill")
                                            label
                                        }.padding(.vertical, 8)
                                    }
                                    .accessibilityAddTraits(hiddenLegend.contains(item.id) ? [] : .isSelected)
                                } else { label }
                            }
                        }.padding(.horizontal)
                    }
                }
                NativeDialectMap(points: visible, fit: 1, mapStyle: style) { id in selected = points.first { $0.id == id } }
                }
                .navigationTitle(ui(title))
                .toolbar {
                    if allowsRotation {
                        ToolbarItem(placement: .topBarLeading) {
                            MapOrientationButton { rotationError = $0.localizedDescription }
                                .frame(width: 44, height: 44)
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) { Button(ui("完成")) { dismiss() } }
                }
                .alert(ui("提示"), isPresented: Binding(get: { rotationError != nil }, set: { if !$0 { rotationError = nil } })) {
                    Button(ui("好")) { rotationError = nil }
                } message: { Text(rotationError ?? "") }
                .sheet(item: $selected) { point in
                    NavigationStack { ScrollView { SpokenText(point.copyText ?? "", voice: point.detailVoice ?? point.voice).padding() }.navigationTitle(point.name) }
                        .presentationDetents([.medium, .large])
                }
        }
    }
}

// The button belongs to the map's actual UIWindowScene, including on multi-window iPad.
private struct MapOrientationButton: UIViewRepresentable {
    let onError: (Error) -> Void

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "rotate.right"), for: .normal)
        button.addAction(UIAction { [weak button] _ in
            guard let scene = button?.window?.windowScene else { return }
            let orientation: UIInterfaceOrientationMask = scene.interfaceOrientation.isLandscape ? .portrait : .landscape
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation), errorHandler: onError)
        }, for: .touchUpInside)
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) {
        button.accessibilityLabel = ui("切換地圖方向")
        button.tintColor = AppTheme.accent
    }
}
