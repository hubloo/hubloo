import SwiftUI

/// The text of the agent in the conversation, at the reading size. It takes a text already parsed
/// by `InlineMarkdown`, so a redraw never parses again.
public struct AgentText: View {
    let content: AttributedString
    let tone: TextTone

    /// The given text, in the given tone.
    public init(_ content: AttributedString, tone: TextTone = .primary) {
        self.content = content
        self.tone = tone
    }

    public var body: some View {
        InlineText(content, role: .text, tone: tone)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A selectable text of a message in one of the reading roles: its inline code laid on a light
/// fill, its links in the accent.
struct InlineText: View {
    let content: AttributedString
    let role: ReadingRole
    let tone: TextTone
    let weight: Font.Weight?
    @Environment(\.theme) private var theme
    @Environment(\.readingSize) private var readingSize

    init(_ content: AttributedString, role: ReadingRole, tone: TextTone = .primary, weight: Font.Weight? = nil) {
        self.content = content
        self.role = role
        self.tone = tone
        self.weight = weight
    }

    var body: some View {
        Text(Self.styled(content, codeFont: role.inlineCodeFont(at: readingSize), codeFill: theme.fill))
            .readingStyle(role, tone: tone, weight: weight)
            .lineSpacing(Spacing.xxxs)
            .tint(theme.accentText)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The text with its inline code in the given font, laid on the given fill; a text without
    /// code is kept as is.
    static func styled(_ content: AttributedString, codeFont: Font, codeFill: Color) -> AttributedString {
        var styled = content
        for run in content.runs where run.inlinePresentationIntent?.contains(.code) == true {
            styled[run.range].font = codeFont
            styled[run.range].backgroundColor = codeFill
        }
        return styled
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
