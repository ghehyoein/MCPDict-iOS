import SwiftUI

struct RimeOptionsView: View {
    let index: RimeIndex
    @State var draft: RimeOptions
    let apply: (RimeOptions) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section(ui("排序")) {
                    ForEach([[RimeAxis]()] + index.orders, id: \.self) { order in
                        let title = order.isEmpty ? ui("原有順序") : order.map(axisName).joined(separator: " → ")
                        choice(title, selected: draft.order == order) { draft.order = order }
                    }
                }
                ForEach(RimeAxis.allCases, id: \.self) { axis in
                    if let values = index.choices[axis] {
                        Section(axisName(axis)) {
                            choice(ui("全部"), selected: draft.filters[axis] == nil) { draft.filters[axis] = nil }
                            ForEach(values, id: \.self) { value in
                                choice(value.isEmpty ? ui("未標註") : value,
                                       selected: draft.filters[axis]?.contains(value) == true) {
                                    draft.toggle(value, for: axis)
                                }
                                .accessibilityIdentifier("rimeFilter-\(axis.rawValue)-\(value)")
                            }
                        }
                    }
                }
                if index.book == "平水韻" {
                    Text(ui("開合、等及重紐依《廣韻》")).font(.footnote).foregroundStyle(.secondary)
                }
                Button(ui("恢復全部")) { draft = RimeOptions() }
            }
            .appPageStyle().navigationTitle(ui("排序與篩選")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(ui("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ui("完成")) { apply(draft); dismiss() }.accessibilityIdentifier("applyRimeOptions")
                }
            }
        }
    }

    private func axisName(_ axis: RimeAxis) -> String {
        if axis == .openness && (index.book == "廣韻" || index.book == "平水韻") { return ui("開合") }
        if axis == .tone && index.book == "蘇州評彈音韻" { return ui("調號") }
        return ui(axis.rawValue)
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(AppAccent.color) }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
