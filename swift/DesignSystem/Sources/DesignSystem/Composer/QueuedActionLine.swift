import SwiftUI

/// A message a button of a card sent while the agent works, waiting in its queue until the agent
/// takes it: the grey line it draws once taken, "Pause · PostgreSQL migration", after the clock of
/// the queue, then "✕" to remove it. It offers neither to edit it, which would send the sentence
/// the agent reads as a message of the user's own, nor to send it now.
public struct QueuedActionLine: View {
    let line: String
    let onRemove: () -> Void
    @Environment(\.theme) private var theme

    /// The line of the waiting message, removed by onRemove.
    public init(_ line: String, onRemove: @escaping () -> Void) {
        self.line = line
        self.onRemove = onRemove
    }

    public var body: some View {
        HStack(spacing: Spacing.xs) {
            Image(.clock)
                .iconSize(.small)
                .foregroundStyle(theme.textSecondary)
                .help(LocalizedStringResource("Queued", bundle: #bundle))
                .accessibilityLabel(LocalizedStringResource("Queued", bundle: #bundle))
            Text(verbatim: line)
                .textStyle(.subtitle, tone: .secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            RoundIconButton(symbol: .close, help: String(localized: "Remove", bundle: #bundle), action: onRemove)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

#Preview("Light") {
    QueuedActionLine("Pause · PostgreSQL migration", onRemove: {})
        .previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    QueuedActionLine("Pause · PostgreSQL migration", onRemove: {})
        .previewSurface(.dark, width: Size.chat)
}
