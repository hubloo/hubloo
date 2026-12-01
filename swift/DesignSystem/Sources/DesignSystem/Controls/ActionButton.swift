import SwiftUI

/// The emphasis of an action button.
public enum ActionButtonStyle: Sendable, Hashable, CaseIterable {
    /// The filled button of the main action of a block.
    case primary
    /// A grey button, for the other actions.
    case secondary
    /// A grey button with a red label, for an action that removes or stops something.
    case destructive
}

/// A capsule button with a short label: the actions a block of the inspector offers. While its
/// action runs, a spinner takes the place of the label and the button no longer answers; a disabled
/// button stays in place, faded.
public struct ActionButton: View {
    let title: String
    let style: ActionButtonStyle
    let isRunning: Bool
    let isDisabled: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme

    /// A button of the given label and emphasis, running action when clicked.
    public init(
        _ title: String, style: ActionButtonStyle = .secondary, isRunning: Bool = false,
        isDisabled: Bool = false, action: @escaping () -> Void
    ) {
        self.title = title
        self.style = style
        self.isRunning = isRunning
        self.isDisabled = isDisabled
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .textStyle(.heading, tone: tone, weight: style == .primary ? .semibold : .regular)
                .lineLimit(1)
                .opacity(isRunning ? 0 : 1)
                .overlay {
                    if isRunning {
                        Spinner(size: .small, tint: style == .primary ? theme.surface : nil)
                    }
                }
                .padding(.vertical, Spacing.xxs)
                .padding(.horizontal, Spacing.sm)
                .background(style == .primary ? theme.textPrimary : theme.surfaceSecondary, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .opacity(isDisabled ? Opacity.faded : 1)
        .disabled(isRunning || isDisabled)
        .accessibilityLabel(title)
    }

    private var tone: TextTone {
        switch style {
        case .primary: .inverse
        case .secondary: .primary
        case .destructive: .danger
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct ActionButtonPreview: View {
    var body: some View {
        HStack(spacing: Spacing.xs) {
            ActionButton("Push", style: .primary) {}
            ActionButton("Rerun") {}
            ActionButton("Cancel", style: .destructive) {}
            ActionButton("Push", style: .primary, isRunning: true) {}
            ActionButton("Push", style: .primary, isDisabled: true) {}
        }
    }
}

#Preview("Light") { ActionButtonPreview().previewSurface(.light) }

#Preview("Dark") { ActionButtonPreview().previewSurface(.dark) }
// swiftlint:enable design_system_text
