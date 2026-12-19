import SwiftUI

enum RimePanel: String, Identifiable, CaseIterable {
    case sort = "排序", filter = "篩選"
    var id: Self { self }
}

struct RimeOptionsView: View {
    let index: RimeIndex
    @State var draft: RimeOptions
    @State var panel: RimePanel
    let apply: (RimeOptions) -> Void
    @Environment(\.dismiss) private var dismiss

    private var compact: Bool { index.sortableAxes.count < 2 }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !compact {
                    Picker(ui("排序與篩選"), selection: $panel) {
                        ForEach(RimePanel.allCases) { item in
                            Text(ui(item.rawValue)).tag(item)
                        }
                    }.pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 6)
                }
                List {
                    if compact {
                        if let axis = index.sortableAxes.first {
                            Section(ui("排序")) {
                                originalOrder
                                choice(axis.title(for: index.book), selected: draft.order == [axis]) {
                                    draft.order = [axis]
                                }.accessibilityIdentifier("rimeSort-" + axis.rawValue)
                            }
                        }
                    } else if panel == .sort {
                        sorting
                    }
                    if compact || panel == .filter {
                        ForEach(RimeAxis.allCases, id: \.self) { axis in
                            if let values = index.choices[axis] {
                                filters(axis, values: values)
                            }
                        }
                    }
                    if index.book == "平水韻" {
                        Text(ui("開合、等及重紐依《廣韻》")).font(.footnote).foregroundStyle(.secondary)
                    }
                    Button(ui("恢復全部")) { draft = RimeOptions() }
                }
                .environment(\.editMode, .constant(!compact && panel == .sort ? .active : .inactive))
                .id(panel)
                .appPageStyle()
            }
            .navigationTitle(ui(compact ? "篩選與分組" : "排序與篩選")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ui("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ui("完成")) { apply(draft); dismiss() }.accessibilityIdentifier("applyRimeOptions")
                }
            }
        }
        .presentationDetents([.fraction(0.68), .large])
        .presentationDragIndicator(.visible)
    }

    private var originalOrder: some View {
        choice(ui("原有順序"), selected: draft.order.isEmpty) { draft.order.removeAll() }
            .accessibilityIdentifier("rimeOriginalOrder")
    }

    @ViewBuilder private var sorting: some View {
        Section { originalOrder }
        if !draft.order.isEmpty {
            Section(ui("優先順序")) {
                ForEach(draft.order, id: \.self) { axis in
                    sortRow(axis, priority: draft.order.firstIndex(of: axis))
                }
                .onMove { draft.order.move(fromOffsets: $0, toOffset: $1) }
            }
        }
        let available = index.sortableAxes.filter { !draft.order.contains($0) }
        if !available.isEmpty {
            Section(ui("可添加")) {
                ForEach(available, id: \.self) { axis in
                    sortRow(axis, priority: nil)
                }
            }
        }
        Text(ui("點選排序項目，拖動已選項目調整優先順序。"))
            .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
    }

    private func filters(_ axis: RimeAxis, values: [String]) -> some View {
        Section(axis.title(for: index.book)) {
            // Some sources contain hundreds of finals. Let List realize only
            // the visible batches while preserving natural widths for IPA.
            let batch = 30
            ForEach(0..<((values.count + batch - 1) / batch), id: \.self) { offset in
                WrappingInformationLayout(spacing: 6) {
                    if offset == 0 {
                        token(ui("全部"), selected: draft.filters[axis] == nil) { draft.filters[axis] = nil }
                            .accessibilityIdentifier("rimeAll-" + axis.rawValue)
                    }
                    ForEach(values.dropFirst(offset * batch).prefix(batch), id: \.self) { value in
                        token(value.isEmpty ? ui("未標註") : value,
                              selected: draft.filters[axis]?.contains(value) == true) {
                            draft.toggle(value, for: axis)
                        }
                        .accessibilityIdentifier("rimeFilter-\(axis.rawValue)-\(value)")
                    }
                }
                .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
    }

    private func token(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            RimeText(title, size: 16).font(.callout)
                .foregroundStyle(selected ? AppAccent.color : Color.primary)
                .padding(.horizontal, 11).frame(minWidth: 40, minHeight: 38)
                .background(selected ? AppAccent.color.opacity(0.16) : Color(uiColor: AppTheme.surface),
                            in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sortRow(_ axis: RimeAxis, priority: Int?) -> some View {
        Button {
            if draft.order.contains(axis) { draft.order.removeAll { $0 == axis } }
            else { draft.order.append(axis) }
        } label: {
            HStack(spacing: 12) {
                Group {
                    if let priority { Text(String(priority + 1)).monospacedDigit().fontWeight(.semibold) }
                    else { Image(systemName: "plus.circle") }
                }
                .foregroundStyle(AppAccent.color).frame(width: 22)
                Text(axis.title(for: index.book)).foregroundStyle(.primary)
                Spacer()
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("rimeSort-" + axis.rawValue)
        .accessibilityAddTraits(priority == nil ? [] : .isSelected)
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
