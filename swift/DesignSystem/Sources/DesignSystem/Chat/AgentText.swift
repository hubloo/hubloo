import SwiftUI

/// The inline Markdown of the conversation: emphasis, inline code and links. Parsing is pure and
/// isolated from the main actor, so the caller can run it in the background and cache the result.
public enum InlineMarkdown {
    /// The attributed text of the given Markdown; a text that is not valid Markdown is kept as
    /// written.
    public static func parse(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }
}

/// The text of the agent in the conversation. It takes a text already parsed by `InlineMarkdown`,
/// so a redraw never parses again.
public struct AgentText: View {
    let content: AttributedString
    let tone: TextTone

    /// The given text, in the given tone.
    public init(_ content: AttributedString, tone: TextTone = .primary) {
        self.content = content
        self.tone = tone
    }

    public var body: some View {
        Text(content)
            .textStyle(.text, tone: tone)
            .lineSpacing(Spacing.xxxs)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private let previewDone = InlineMarkdown.parse(
    "C'est fait : le middleware `requireAuth` protège **toutes** les routes, et la PR #142 est ouverte.")
private let previewAside = InlineMarkdown.parse("Le token est vérifié route par route.")

#Preview("Light") {
    VStack(alignment: .leading, spacing: Spacing.m) {
        AgentText(previewDone)
        AgentText(previewAside, tone: .secondary)
    }
    .previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    VStack(alignment: .leading, spacing: Spacing.m) {
        AgentText(previewDone)
        AgentText(previewAside, tone: .secondary)
    }
    .previewSurface(.dark, width: Size.chat)
}
