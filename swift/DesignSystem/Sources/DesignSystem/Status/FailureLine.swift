import SwiftUI

/// FailureLine says, in a short grey line behind a red sign, that something the user asked for
/// failed, with the button that tries it again when there is one: a message not sent above the
/// composer, a conversation that did not load.
public struct FailureLine: View {
    let text: AttributedString
    let lineLimit: Int?
    let retryTitle: String?
    let retry: (() -> Void)?
    @Environment(\.theme) private var theme

    /// The line saying text, on lineLimit lines at most, as many as it takes when nil, with a button
    /// running retry when given, titled retryTitle, "Retry" when none: another title tells apart what
    /// it tries again when two lines stand one above the other.
    public init(_ text: String, lineLimit: Int? = 1, retryTitle: String? = nil, retry: (() -> Void)? = nil) {
        self.init(AttributedString(text), lineLimit: lineLimit, retryTitle: retryTitle, retry: retry)
    }

    /// The line saying text, written in Markdown: a command between backquotes, as `hubloo pair`, is
    /// set in the font of code.
    public init(markdown text: String, lineLimit: Int? = 1, retryTitle: String? = nil, retry: (() -> Void)? = nil) {
        self.init(InlineMarkdown.parse(text), lineLimit: lineLimit, retryTitle: retryTitle, retry: retry)
    }

    private init(_ text: AttributedString, lineLimit: Int?, retryTitle: String?, retry: (() -> Void)?) {
        self.text = text
        self.lineLimit = lineLimit
        self.retryTitle = retryTitle
        self.retry = retry
    }

    public var body: some View {
        HStack(spacing: Spacing.xs) {
            // A text on several lines keeps its sign beside its first line.
            HStack(alignment: lineLimit == 1 ? .center : .top, spacing: Spacing.xs) {
                Image(.alert)
                    .iconSize(.small)
                    .foregroundStyle(theme.danger)
                    .accessibilityHidden(true)
                Text(text)
                    .textStyle(.heading, tone: .secondary, weight: .regular)
                    .lineLimit(lineLimit)
                    .fixedSize(horizontal: false, vertical: lineLimit == nil)
            }
            .accessibilityElement(children: .combine)
            if let retry {
                ActionButton(retryTitle ?? String(localized: "Retry", bundle: #bundle), action: retry)
            }
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
#Preview("Light") {
    VStack(alignment: .leading, spacing: Spacing.m) {
        FailureLine("Message not sent", retry: {})
        FailureLine("Conversation not loaded")
        FailureLine("Not reached yet: Tesla. Your old key stays until they all have the new one.", lineLimit: nil)
            .frame(width: Size.confirmation)
    }
    .previewSurface(.light)
}

#Preview("Dark") {
    VStack(alignment: .leading, spacing: Spacing.m) {
        FailureLine("Message not sent", retry: {})
        FailureLine("Conversation not loaded")
    }
    .previewSurface(.dark)
}
// swiftlint:enable design_system_text
