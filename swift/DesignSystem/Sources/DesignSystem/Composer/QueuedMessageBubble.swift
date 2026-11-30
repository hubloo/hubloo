import SwiftUI

/// A message written while the agent works, waiting in the conversation: a faded bubble with a clock,
/// "↑" to send it now (the agent stops to read it) and "✕" to cancel it.
public struct QueuedMessageBubble: View {
    let text: String
    let isRefused: Bool
    let onSendNow: () -> Void
    let onCancel: () -> Void
    @Environment(\.theme) private var theme

    /// The bubble of the given waiting message; a message the service refused for good shows the
    /// icon of a failure in place of the clock, and waits for the user to send it again or cancel it.
    public init(
        _ text: String, isRefused: Bool = false, onSendNow: @escaping () -> Void, onCancel: @escaping () -> Void
    ) {
        self.text = text
        self.isRefused = isRefused
        self.onSendNow = onSendNow
        self.onCancel = onCancel
    }

    public var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: Size.bubbleIndent)
            HStack(spacing: Spacing.xs) {
                if isRefused {
                    StatusIcon(.failed, size: .medium)
                        .help("Refusé")
                        .accessibilityLabel("Refusé")
                }
                Group {
                    if !isRefused {
                        Image(.clock)
                            .iconSize(.medium)
                            .foregroundStyle(theme.textSecondary)
                            .accessibilityLabel("En attente")
                    }
                    Text(text).textStyle(.text).lineLimit(3)
                }
                .opacity(Opacity.faded)
                HStack(spacing: Spacing.xxs) {
                    RoundIconButton(symbol: .send, help: "Envoyer maintenant", action: onSendNow)
                    RoundIconButton(symbol: .close, help: "Annuler", action: onCancel)
                }
                .padding(.leading, Spacing.xs)
            }
            .padding(.vertical, Spacing.s)
            .padding(.horizontal, Spacing.m)
            .background(theme.userBubble, in: BubbleShape())
        }
    }
}

/// A small round button on a card-colored disc, inside a bubble.
private struct RoundIconButton: View {
    let symbol: Symbol
    let help: String
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            Image(symbol)
                .iconSize(.small)
                .foregroundStyle(theme.textPrimary)
                .frame(width: Size.smallControl, height: Size.smallControl)
                .background(theme.surface, in: .circle)
                .elevation(.raised)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

#Preview("Light") {
    QueuedMessageBubble("et ajoute aussi des tests e2e", onSendNow: {}, onCancel: {})
        .previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    QueuedMessageBubble("et ajoute aussi des tests e2e", onSendNow: {}, onCancel: {})
        .previewSurface(.dark, width: Size.chat)
}
