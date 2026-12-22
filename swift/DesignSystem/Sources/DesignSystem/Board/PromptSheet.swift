import SwiftUI

/// PromptSheet asks for one line of text: its title, the field, then Cancel and the action, which
/// Return presses once something is typed.
public struct PromptSheet: View {
    let title: String
    let placeholder: String
    let action: String
    let onSubmit: (String) -> Void
    @State private var text = ""
    @State private var isSubmitted = false
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    /// The sheet of the given title, whose field shows placeholder and whose button reads action.
    public init(_ title: String, placeholder: String, action: String, onSubmit: @escaping (String) -> Void) {
        self.title = title
        self.placeholder = placeholder
        self.action = action
        self.onSubmit = onSubmit
    }

    private var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(title).textStyle(.heading)
            InputField(placeholder, text: $text, style: .onCard).focused($isFocused).onSubmit(submit)
            HStack(spacing: Spacing.s) {
                Spacer(minLength: 0)
                ActionButton(String(localized: "Cancel", bundle: #bundle)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                ActionButton(action, style: .prominent, isDisabled: typed.isEmpty, action: submit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.l)
        .frame(width: Size.confirmation, alignment: .leading)
        .background(theme.surface)
        .onAppear { isFocused = true }
    }

    /// The field takes Return itself while it is edited, and the button may too: the first one counts.
    private func submit() {
        guard !typed.isEmpty, !isSubmitted else { return }
        isSubmitted = true
        onSubmit(typed)
        dismiss()
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
#Preview("Light") {
    PromptSheet("Add a link", placeholder: "https://…", action: "Add") { _ in }.previewSurface(.light)
}

#Preview("Dark") {
    PromptSheet("Add a link", placeholder: "https://…", action: "Add") { _ in }.previewSurface(.dark)
}
// swiftlint:enable design_system_text
