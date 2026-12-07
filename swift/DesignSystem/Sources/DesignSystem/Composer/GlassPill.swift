import SwiftUI

/// GlassPill sets a line of the composer apart on a capsule of Liquid Glass of its own, above the
/// bubble: the activity of the agent, a lost connection, a send that failed. The conversation scrolls
/// under it, blurred by its glass as under the bubble; a surface laid under the line would hide
/// the glass of the bubble too. Its side padding is the leading padding of the bubble, so its
/// spinner or its sign stands over the text of the bubble.
public struct GlassPill<Content: View>: View {
    let content: Content
    @Environment(\.theme) private var theme

    /// A pill holding the given line.
    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .padding(.vertical, Spacing.xs)
            .padding(.horizontal, Spacing.l)
            .glassEffect(.regular.tint(theme.glass), in: .capsule)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct GlassPillPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            GlassPill { ActivityLine(phase: .tool, elapsed: 80, detail: .text("Bash")) }
            GlassPill { ActivityLine(phase: .waiting, elapsed: 45, detail: .text("no answer"), isStalled: true) }
            GlassPill { FailureLine("Message not sent", retry: {}) }
            ComposerSampleView(isRunning: true)
        }
    }
}
// swiftlint:enable design_system_text

#Preview("Light") { GlassPillPreview().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { GlassPillPreview().previewSurface(.dark, width: Size.chat) }
