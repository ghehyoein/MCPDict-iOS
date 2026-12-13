import SwiftUI

extension View {
    // Explicit surfaces keep a List row and a standalone field identical.
    func queryInputBox() -> some View {
        let box = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return textFieldStyle(.plain)
            .font(.body)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            .background(Color(uiColor: .systemBackground), in: box)
            .overlay(box.strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
                .allowsHitTesting(false))
    }
}

// UITextField's built-in clear button fades independently of SwiftUI
// transactions. Keep the native editor and control only its trailing view.
@MainActor
enum InputClearButton {
    private final class ClearButton: UIButton {}

    static func update(_ event: Notification) {
        guard let field = event.object as? UITextField, !(field is UISearchTextField),
              field.rightView == nil || field.rightView is ClearButton else { return }
        let editing = event.name != UITextField.textDidEndEditingNotification && field.isEditing
        let visible = editing && field.hasText
        guard visible != (field.rightView is ClearButton) else { return }
        UIView.performWithoutAnimation {
            if visible {
                let button = ClearButton(frame: CGRect(x: 0, y: 0, width: 24, height: 30))
                button.setImage(UIImage(systemName: "xmark.circle.fill",
                                        withConfiguration: UIImage.SymbolConfiguration(pointSize: 15)), for: .normal)
                button.tintColor = .tertiaryLabel
                button.accessibilityLabel = ui("清除")
                button.accessibilityIdentifier = "clearInput"
                button.addAction(UIAction { [weak field] _ in
                    guard let field, field.isEditing else { return }
                    field.unmarkText()
                    guard let contents = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument) else { return }
                    field.replace(contents, withText: "")
                }, for: .touchUpInside)
                field.rightView = button
                field.rightViewMode = .always
            } else {
                field.rightViewMode = .never
                field.rightView = nil
            }
            field.layoutIfNeeded()
        }
    }
}
