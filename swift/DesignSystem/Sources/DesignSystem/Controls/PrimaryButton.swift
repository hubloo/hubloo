import SwiftUI

/// PrimaryButton is the one strong action of a screen, "Start": a capsule of the main text
/// color with the text of the card on it, faded while disabled.
public struct PrimaryButton: View {
    let title: String
    let isEnabled: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// PrimaryButton runs action while enabled, and answers the return key.
    public init(_ title: String, isEnabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.isEnabled = isEnabled
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .font(TextStyle.heading.font)
                .foregroundStyle(theme.surface)
                .padding(.vertical, Spacing.s)
                .padding(.horizontal, Spacing.xl)
                .background(isHovered && isEnabled ? theme.textPrimaryHover : theme.textPrimary, in: .capsule)
                .opacity(isEnabled ? 1 : Opacity.faded)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
        .disabled(!isEnabled)
        .keyboardShortcut(.defaultAction)
    }
}

/// SecondaryButton is a quiet action inside a settings row, "Edit…" or "Disconnect": its text
/// on the card color, without a border.
public struct SecondaryButton: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.theme) private var theme

    /// SecondaryButton runs action.
    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .textStyle(.heading, tone: .primary, weight: .regular)
                .padding(.vertical, Spacing.xxs)
                .padding(.horizontal, Spacing.sm)
                .background(
                    isHovered && isEnabled ? theme.surfaceSecondaryHover : theme.surface,
                    in: .rect(cornerRadius: Radius.tight)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct ButtonsPreview: View {
    var body: some View {
        VStack(spacing: Spacing.m) {
            PrimaryButton("Start") {}
            PrimaryButton("Start", isEnabled: false) {}
            SecondaryButton("Edit…") {}
                .padding(Spacing.s)
                .surface(.group)
        }
    }
}

#Preview("Light") { ButtonsPreview().previewSurface(.light) }

#Preview("Dark") { ButtonsPreview().previewSurface(.dark) }
// swiftlint:enable design_system_text
