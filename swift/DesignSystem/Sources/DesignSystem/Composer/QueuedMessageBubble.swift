import SwiftUI

/// A message written while the agent works, waiting in its queue until the agent takes it: a bubble
/// with a clock, the thumbnails of its images and its whole text, then "↑" to send it now (the turn
/// under way makes way for it), the pencil to edit it and "✕" to remove it.
public struct QueuedMessageBubble: View {
    let text: String
    let images: [CGImage]
    let span: BubbleSpan
    let onSendNow: () -> Void
    let onEdit: () -> Void
    let onRemove: () -> Void
    @Environment(\.theme) private var theme

    /// The bubble of the given waiting message, as wide as span lets it.
    public init(
        _ text: String, images: [CGImage] = [], span: BubbleSpan = .share, onSendNow: @escaping () -> Void,
        onEdit: @escaping () -> Void, onRemove: @escaping () -> Void
    ) {
        self.text = text
        self.images = images
        self.span = span
        self.onSendNow = onSendNow
        self.onEdit = onEdit
        self.onRemove = onRemove
    }

    public var body: some View {
        BubbleRow(span: span) {
            HStack(alignment: .top, spacing: Spacing.xs) {
                Image(.clock)
                    .iconSize(.medium)
                    .foregroundStyle(theme.textSecondary)
                    .frame(height: Size.smallControl)
                    .help(LocalizedStringResource("Queued", bundle: #bundle))
                    .accessibilityLabel(LocalizedStringResource("Queued", bundle: #bundle))
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    if !images.isEmpty {
                        FlowLayout(spacing: Spacing.xxs) {
                            ForEach(images.indices, id: \.self) { index in
                                ImageThumbnail(images[index], side: Size.queuedImage)
                            }
                        }
                    }
                    if !text.isEmpty {
                        Text(verbatim: text)
                            .textStyle(.text, tone: .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, Spacing.inset)
                HStack(spacing: Spacing.xxs) {
                    RoundIconButton(
                        symbol: .send, help: String(localized: "Send now", bundle: #bundle), action: onSendNow)
                    RoundIconButton(symbol: .edit, help: String(localized: "Edit", bundle: #bundle), action: onEdit)
                    RoundIconButton(
                        symbol: .close, help: String(localized: "Remove", bundle: #bundle), action: onRemove)
                }
                .padding(.leading, Spacing.xs)
            }
            .padding(.vertical, Spacing.s)
            .padding(.horizontal, Spacing.m)
            .background(theme.userBubble, in: BubbleShape())
            .accessibilityElement(children: .contain)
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
    VStack(spacing: Spacing.l) {
        QueuedMessageBubble("and add e2e tests too", onSendNow: {}, onEdit: {}, onRemove: {})
        QueuedMessageBubble(
            "Don't code, don't code: it is only to make a list. Stop everything, and give me the list of what I just "
                + "told you, please.",
            onSendNow: {}, onEdit: {}, onRemove: {})
    }
    .previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    QueuedMessageBubble("and add e2e tests too", onSendNow: {}, onEdit: {}, onRemove: {})
        .previewSurface(.dark, width: Size.chat)
}
