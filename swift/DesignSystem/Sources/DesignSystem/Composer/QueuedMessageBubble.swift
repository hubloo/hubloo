import SwiftUI

/// A message written while the agent works, waiting in the conversation: a faded bubble with a clock,
/// the thumbnails of its images, "↑" to send it now (the agent stops to read it) and "✕" to cancel it.
public struct QueuedMessageBubble: View {
    let text: String
    let images: [CGImage]
    let isRefused: Bool
    let onSendNow: () -> Void
    let onCancel: () -> Void
    @Environment(\.theme) private var theme

    /// The bubble of the given waiting message; a message the service refused for good shows the
    /// icon of a failure in place of the clock, and waits for the user to send it again or cancel it.
    public init(
        _ text: String, images: [CGImage] = [], isRefused: Bool = false, onSendNow: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.text = text
        self.images = images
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
                        .help(LocalizedStringResource("Refused", bundle: #bundle))
                        .accessibilityLabel(LocalizedStringResource("Refused", bundle: #bundle))
                }
                Group {
                    if !isRefused {
                        Image(.clock)
                            .iconSize(.medium)
                            .foregroundStyle(theme.textSecondary)
                            .accessibilityLabel(LocalizedStringResource("Queued", bundle: #bundle))
                    }
                    ForEach(images.indices, id: \.self) { index in
                        ImageThumbnail(images[index], side: Size.queuedImage)
                    }
                    if !text.isEmpty {
                        Text(text).textStyle(.text).lineLimit(3)
                    }
                }
                .opacity(Opacity.faded)
                HStack(spacing: Spacing.xxs) {
                    RoundIconButton(
                        symbol: .send, help: String(localized: "Send now", bundle: #bundle), action: onSendNow)
                    RoundIconButton(
                        symbol: .close, help: String(localized: "Cancel", bundle: #bundle), action: onCancel)
                }
                .padding(.leading, Spacing.xs)
            }
            .padding(.vertical, Spacing.s)
            .padding(.horizontal, Spacing.m)
            .background(theme.userBubble, in: BubbleShape())
        }
    }
}

/// A small round button on a card-colored disc, inside a bubble or at the corner of a chip.
struct RoundIconButton: View {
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
    QueuedMessageBubble("and add e2e tests too", onSendNow: {}, onCancel: {})
        .previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    QueuedMessageBubble("and add e2e tests too", onSendNow: {}, onCancel: {})
        .previewSurface(.dark, width: Size.chat)
}
