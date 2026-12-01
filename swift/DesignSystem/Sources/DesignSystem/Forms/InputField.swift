import SwiftUI

/// InputFieldStyle is what an input field is laid on.
public enum InputFieldStyle: Sendable {
    /// In a grey settings group: a small field of card color.
    case inGroup
    /// On a card, as the first name of the onboarding: a larger grey field.
    case onCard
}

/// InputField is a text field without a border: a filled field of the design system. A secret
/// field hides its text behind dots until its eye is clicked.
public struct InputField: View {
    let placeholder: String
    @Binding var text: String
    let style: InputFieldStyle
    let mono: Bool
    let isSecret: Bool
    @State private var isRevealed = false
    @Environment(\.theme) private var theme

    /// InputField edits text, showing placeholder while it is empty, in the monospaced style for code
    /// and hidden for a secret.
    public init(
        _ placeholder: String, text: Binding<String>, style: InputFieldStyle = .inGroup, mono: Bool = false,
        isSecret: Bool = false
    ) {
        self.placeholder = placeholder
        _text = text
        self.style = style
        self.mono = mono
        self.isSecret = isSecret
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            field
                .textFieldStyle(.plain)
                .textStyle(textStyle, tone: .primary, weight: mono ? nil : .regular)
            if isSecret {
                Button {
                    isRevealed.toggle()
                } label: {
                    Image(isRevealed ? .hide : .read)
                        .iconSize(.small)
                        .foregroundStyle(theme.textSecondary)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(
                    isRevealed
                        ? LocalizedStringResource("Hide", bundle: #bundle)
                        : LocalizedStringResource("Show", bundle: #bundle)
                )
                .accessibilityLabel(
                    isRevealed
                        ? LocalizedStringResource("Hide", bundle: #bundle)
                        : LocalizedStringResource("Show", bundle: #bundle))
            }
        }
        .padding(.vertical, style == .inGroup ? Spacing.xxs : Spacing.s)
        .padding(.horizontal, style == .inGroup ? Spacing.s : Spacing.m)
        .background(
            style == .inGroup ? theme.surface : theme.surfaceSecondary,
            in: .rect(cornerRadius: style == .inGroup ? Radius.tight : Radius.small))
    }

    @ViewBuilder private var field: some View {
        if isSecret && !isRevealed {
            SecureField(placeholder, text: $text)
        } else {
            TextField(placeholder, text: $text)
        }
    }

    private var textStyle: TextStyle {
        mono ? .mono : (style == .inGroup ? .heading : .text)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct InputFieldPreview: View {
    @State private var name = "Maxime"
    @State private var key = "sk-ant-api03-3f9a"
    @State private var url = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            InputField("Your first name", text: $name, style: .onCard)
            SettingsGroup("Connection") {
                SettingsRow("API key") {
                    InputField("sk-ant-…", text: $key, mono: true, isSecret: true).frame(width: Size.field)
                }
                SettingsRow("Base URL") { InputField("default", text: $url, mono: true).frame(width: Size.field) }
            }
        }
    }
}

#Preview("Light") { InputFieldPreview().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { InputFieldPreview().previewSurface(.dark, width: Size.chat) }
// swiftlint:enable design_system_text
