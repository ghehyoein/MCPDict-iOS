import SwiftUI

struct QueryHistoryEntry: Codable, Identifiable, Equatable {
    var query: String
    var mode: String
    var id: String { mode + "\u{0}" + query }
}
enum QueryHistory {
    private static func key(_ namespace: String) -> String { "queryHistory." + namespace }

    static func entries(_ namespace: String) -> [QueryHistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: key(namespace)) else { return [] }
        return (try? JSONDecoder().decode([QueryHistoryEntry].self, from: data)) ?? []
    }
    static func clear(_ namespace: String) {
        UserDefaults.standard.removeObject(forKey: key(namespace))
    }
    static func remove(_ entry: QueryHistoryEntry, namespace: String) {
        // The order may have changed since the swipe began. Match the query AND its mode.
        let remaining = entries(namespace).filter { $0.id != entry.id }
        save(remaining, namespace: namespace)
    }
    private static func save(_ values: [QueryHistoryEntry], namespace: String) {
        guard !values.isEmpty else { clear(namespace); return }
        if let data = try? JSONEncoder().encode(Array(values.prefix(10))) { UserDefaults.standard.set(data, forKey: key(namespace)) }
    }
    static func record(_ query: String, mode: SearchMode, namespace: String) {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let entry = QueryHistoryEntry(query: query, mode: mode.rawValue)
        save([entry] + entries(namespace).filter { $0.id != entry.id }, namespace: namespace)
    }
}
private struct QueryHistoryDropdown: View {
    let namespace: String
    let maximumHeight: CGFloat
    @Binding var entries: [QueryHistoryEntry]
    let requestClear: () -> Void
    let select: (QueryHistoryEntry) -> Void

    var body: some View {
        VStack(spacing: 0) {
            List {
                ForEach(entries) { entry in
                    Button { select(entry) } label: {
                        HStack {
                            Text(entry.query).lineLimit(1)
                            Spacer()
                            Text(ui(entry.mode)).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("history-" + namespace + "-" + entry.query)
                    .swipeActions {
                        Button(ui("刪除"), role: .destructive) {
                            QueryHistory.remove(entry, namespace: namespace)
                            entries = QueryHistory.entries(namespace)
                        }
                    }
                }
            }.appPageStyle(background: AppTheme.surface).listStyle(.plain)
            Divider()
            Button(role: .destructive, action: requestClear) {
                Text(ui("刪除")).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).frame(height: min(44, maximumHeight)).contentShape(Rectangle())
            }.accessibilityIdentifier("clearHistory-" + namespace)
        }.frame(height: min(maximumHeight, CGFloat(entries.count + 1) * 44))
    }
}

// Resolve the input row's anchor above the containing List/VStack. A row-level
// overlay would be clipped by List cells or covered by the language selector.
private struct QueryHistoryAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}
extension View {
    func queryHistoryAnchor(_ namespace: String) -> some View {
        anchorPreference(key: QueryHistoryAnchorKey.self, value: .bounds) { [namespace: $0] }
    }
    func queryHistoryOverlay(_ namespace: String, presented: Binding<Bool>, select: @escaping (QueryHistoryEntry) -> Void) -> some View {
        modifier(QueryHistoryOverlay(namespace: namespace, presented: presented, select: select))
    }
}

private struct QueryHistoryOverlay: ViewModifier {
    let namespace: String
    @Binding var presented: Bool
    let select: (QueryHistoryEntry) -> Void
    @State private var entries: [QueryHistoryEntry] = []
    @State private var confirmClear = false

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(QueryHistoryAnchorKey.self) { anchors in
            GeometryReader { geometry in
                if presented, !entries.isEmpty, let anchor = anchors[namespace] {
                    let frame = geometry[anchor]
                    let room = max(0, geometry.size.height - frame.maxY - 8)
                    if frame.maxY > 0, frame.minY < geometry.size.height {
                        ZStack(alignment: .topLeading) {
                            // Leave the input row uncovered so typing, search and clear
                            // still receive their first tap while history is open.
                            Color.clear.contentShape(Rectangle())
                                .frame(height: max(0, frame.minY))
                                .onTapGesture { presented = false }
                            Color.clear.contentShape(Rectangle())
                                .frame(height: max(0, geometry.size.height - frame.maxY))
                                .offset(y: max(0, frame.maxY))
                                .onTapGesture { presented = false }
                                .accessibilityIdentifier("historyDismiss-" + namespace)
                            if room >= 44 {
                                QueryHistoryDropdown(namespace: namespace, maximumHeight: min(240, room),
                                                     entries: $entries, requestClear: {
                                    presented = false
                                    confirmClear = true
                                }) { entry in
                                    presented = false
                                    select(entry)
                                }
                                .frame(width: frame.width)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .white.withAlphaComponent(0.32) : .secondaryLabel.withAlphaComponent(0.2) })))
                                .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
                                .offset(x: frame.minX, y: frame.maxY + 4)
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: presented, initial: true) { _, open in
            entries = open ? QueryHistory.entries(namespace) : []
        }
        // Presenting an alert resigns keyboard focus and removes the dropdown.
        // Keep its state and destructive action alive on the containing page.
        .alert(ui("是否確定刪除所有歷史記錄"), isPresented: $confirmClear) {
            Button(ui("取消"), role: .cancel) {}
            Button(ui("刪除"), role: .destructive) {
                QueryHistory.clear(namespace)
                entries = []
            }
        }
    }
}
