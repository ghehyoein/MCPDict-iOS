import SwiftUI

struct MapCategorySheet: View {
    let categories: [String]
    let select: (MapToneSelection) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 8)], spacing: 8) {
                    ForEach(categories, id: \.self) { name in
                        Button {
                            select(MapToneSelection(categories: categories, current: name))
                            dismiss()
                        } label: {
                            Text(name).font(.callout)
                                .padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: 44)
                                .background(AppAccent.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                        }
                        .accessibilityIdentifier("chooseMapCategory-" + name)
                    }
                }.padding()
            }
            .appPageStyle().navigationTitle(ui("按調類比較")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ui("取消")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
