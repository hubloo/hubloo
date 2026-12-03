import SwiftUI

/// FailureLine says, in a short grey line behind a red sign, that something the user asked for
/// failed, with the button that tries it again when there is one: a message not sent above the
/// composer, a conversation that did not load.
public struct FailureLine: View {
    let text: String
    let retryTitle: String?
    let retry: (() -> Void)?
    @Environment(\.theme) private var theme

    /// The line saying text, with a button running retry when given, titled retryTitle, "Retry"
    /// when none: another title tells apart what it tries again when two lines stand one above the
    /// other.
    public init(_ text: String, retryTitle: String? = nil, retry: (() -> Void)? = nil) {
        self.text = text
        self.retryTitle = retryTitle
        self.retry = retry
    }

    public var body: some View {
        HStack(spacing: Spacing.xs) {
            HStack(spacing: Spacing.xs) {
                Image(.alert)
                    .iconSize(.small)
                    .foregroundStyle(theme.danger)
                    .accessibilityHidden(true)
                Text(text)
                    .textStyle(.heading, tone: .secondary, weight: .regular)
                    .lineLimit(1)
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
