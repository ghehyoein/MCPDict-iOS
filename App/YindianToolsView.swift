import SwiftUI

struct ToolsHomeView: View {
    @ScaledMetric(relativeTo: .subheadline) private var tileWidth: CGFloat = 104

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 10)], spacing: 10) {
                    tile("猜方言", "location.circle") { GuessGameView(kind: .language) }
                    tile("猜字", "character.magnify") { GuessGameView(kind: .character) }
                    tile("長文注音", "text.alignleft") { LongTextView() }
                    tile("廣韻總覽", "books.vertical") { GuangyunOverview() }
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
                Image(systemName: icon)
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
        let hiddenNames = legend.filter { hiddenLegend.contains($0.id) }
            .reduce(into: Set<String>()) { $0.formUnion($1.names) }
        let visible = hiddenNames.isEmpty ? eligible : eligible.filter { !hiddenNames.contains($0.id) }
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
                .toolbar { Button(ui("完成")) { dismiss() } }
                .sheet(item: $selected) { point in
                    NavigationStack { ScrollView { SystemText(point.copyText ?? "").padding() }.navigationTitle(point.name) }
                        .presentationDetents([.medium, .large])
                }
        }
    }
}
