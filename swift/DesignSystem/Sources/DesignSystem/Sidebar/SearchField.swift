import SwiftUI

/// SearchField is the field of the search view and of the folder menu: a magnifying glass and the
/// text on a light fill, without a border.
public struct SearchField: View {
    let placeholder: String
    @Binding var text: String
    let isFocused: FocusState<Bool>.Binding
    @Environment(\.theme) private var theme

    /// SearchField edits text, showing placeholder while it is empty; isFocused lets the screen
    /// give it the focus, as ⌘K does.
    public init(_ placeholder: String, text: Binding<String>, isFocused: FocusState<Bool>.Binding) {
        self.placeholder = placeholder
        _text = text
        self.isFocused = isFocused
    }

    public var body: some View {
        HStack(spacing: Spacing.xs) {
            Image(.search)
                .iconSize(.medium)
                .foregroundStyle(theme.textSecondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .textStyle(.heading, tone: .primary, weight: .regular)
                .focused(isFocused)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(.clear)
                        .iconSize(.small)
                        .foregroundStyle(theme.textSecondary)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(LocalizedStringResource("Clear", bundle: #bundle))
                .accessibilityLabel(LocalizedStringResource("Clear", bundle: #bundle))
            }
        }
        .padding(.vertical, Spacing.xs)
        .padding(.horizontal, Spacing.sm)
        .background(theme.fill, in: .rect(cornerRadius: Radius.small))
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct SearchFieldPreview: View {
    @State private var text = "middleware"
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: Spacing.s) {
            SearchField("Search", text: $text, isFocused: $isFocused)
            SearchField("Search or paste a path…", text: .constant(""), isFocused: $isFocused)
        }
    }
}

#Preview("Light") { SearchFieldPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { SearchFieldPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
// swiftlint:enable design_system_text
