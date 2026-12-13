import SwiftUI

struct AddToSchemes: View {
    @ObservedObject var state: LanguageSelectionState
    let language: String
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<String>()
    @State private var name = ""
    @State private var filter = ""
    @State private var invalid = false
    var body: some View {
        List {
            Section(language) {
                ForEach(state.custom.schemes.filter { filter.isEmpty || InterfaceLanguage.matches($0.name, filter) }) { scheme in
                    let exists = scheme.languages.contains(language)
                    Button {
                        if !selection.insert(scheme.name).inserted { selection.remove(scheme.name) }
                    } label: {
                        HStack {
                            Image(systemName: exists || selection.contains(scheme.name) ? "checkmark.square.fill" : "square")
                            Text(scheme.name).foregroundStyle(.primary)
                            Spacer()
                            Text(String(scheme.languages.count)).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.disabled(exists)
                }
            }
            Section(ui("新建")) {
                TextField(ui("方案名稱（空格可分級，如：江淮 洪巢）"), text: $name)
            }
        }
        .searchable(text: $filter)
        .navigationTitle(ui("將該語言加入自選語言"))
        .toolbar {
            Button(ui("保存")) {
                var custom = state.custom
                if !name.isEmpty {
                    let current = custom.current
                    guard custom.create(name) else { invalid = true; return }
                    selection.insert(custom.current)
                    custom.current = current
                }
                for index in custom.schemes.indices where selection.contains(custom.schemes[index].name) {
                    custom.schemes[index].languages.insert(language)
                }
                state.custom = custom
                dismiss()
            }.disabled(selection.isEmpty && name.isEmpty)
        }
        .alert(ui("方案名稱不能為空或重複"), isPresented: $invalid) { Button(ui("好")) {} }
    }
}
