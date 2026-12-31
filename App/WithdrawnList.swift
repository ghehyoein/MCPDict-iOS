import SwiftUI

struct WithdrawnList: View {
    let tables: [TablePackage]
    let words: Bool
    let busy: Bool
    var removing = false
    let inspect: (TablePackage) -> Void
    let remove: ([TablePackage]) -> Void

    @State private var editing = false
    @State private var selection = Set<String>()
    @State private var pending: [TablePackage]?

    private var removeTitle: String { ui(words ? "詞表移除" : "字表移除") }

    var body: some View {
        List {
            Section {
                if tables.isEmpty {
                    SystemText(ui(words ? "沒有已撤詞表" : "沒有已撤字表")).foregroundStyle(.secondary)
                }
                ForEach(tables) { table in row(table) }
            } footer: {
                Text(ui(words ? "以下詞表不在目前目錄中，可能已撤下或改名。已下載資料仍保留；向左滑動可手動移除。"
                              : "以下字表不在目前目錄中，可能已撤下或改名。已下載資料仍保留；向左滑動可手動移除。"))
                Text(ui("點按「編輯」可批量移除。移除後可在「最近刪除」中還原，保留 30 天。"))
            }
        }
        .appPageStyle()
        .navigationTitle(ui(words ? "已撤詞表" : "已撤字表")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(ui(editing ? "完成" : "編輯")) {
                    editing.toggle()
                    selection.removeAll()
                }
                .disabled(busy || tables.isEmpty)
                .accessibilityIdentifier("withdrawnEdit")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if removing {
                ProgressView(ui("正在移除"))
                    .frame(maxWidth: .infinity).padding(.vertical, 12).background(.bar)
            } else if editing {
                actions.disabled(busy)
            }
        }
        .onChange(of: tables) { _, current in
            pending = nil
            selection.formIntersection(current.map(\.id))
            if current.isEmpty { editing = false }
        }
        .onChange(of: busy) { _, active in if active { pending = nil } }
        .alert(ui(words ? "是否確定移除所選詞表？" : "是否確定移除所選字表？"),
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
               presenting: pending) { items in
            Button(removeTitle, role: .destructive) { if !busy { remove(items) } }.disabled(busy)
            Button(ui("取消"), role: .cancel) {}
        } message: { items in
            Text(items.count == 1 ? items[0].name : ui("已選 \(items.count) 份"))
        }
    }

    private func row(_ table: TablePackage) -> some View {
        let selected = selection.contains(table.id)
        return Button {
            if !editing { inspect(table) }
            else if selected { selection.remove(table.id) }
            else { selection.insert(table.id) }
        } label: {
            HStack(spacing: 12) {
                if editing {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? AppAccent.color : Color.secondary)
                }
                LanguageBadge(name: table.name, table: table)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(editing && busy)
        .accessibilityLabel(table.name)
        .accessibilityIdentifier("withdrawnRow-" + table.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !editing {
                // A destructive swipe can animate the row away before confirmation.
                // Only the alert's destructive button actually submits a removal.
                Button(removeTitle) { pending = [table] }
                    .tint(.red).disabled(busy).accessibilityIdentifier("withdrawnSwipeRemove")
            }
        }
    }

    private var actions: some View {
        let all = Button(ui("全選")) { selection = Set(tables.map(\.id)) }
            .disabled(selection.count == tables.count).accessibilityIdentifier("withdrawnSelectAll")
        let clear = Button(ui("清空")) { selection.removeAll() }
            .disabled(selection.isEmpty).accessibilityIdentifier("withdrawnClear")
        let count = Text(ui("已選 \(selection.count) 份")).accessibilityIdentifier("withdrawnCount")
        let discard = Button(removeTitle, role: .destructive) {
            pending = tables.filter { selection.contains($0.id) }
        }
        .tint(.red).disabled(selection.isEmpty).accessibilityIdentifier("withdrawnRemove")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { all; clear; Spacer(minLength: 4); count; discard }
            VStack {
                HStack { all; Spacer(); clear }
                HStack { count; Spacer(); discard }
            }
        }
        .font(.subheadline).buttonStyle(.borderless)
        .padding(.horizontal).padding(.vertical, 12).background(.bar)
    }
}
