import SwiftUI

/// HighlightedSpan is a piece of a text found by a search, marked when it is a word of the query.
public struct HighlightedSpan: Hashable, Sendable {
    /// The text of the piece.
    public var text: String
    /// Whether it is a word of the query, to highlight.
    public var isMatch: Bool

    /// HighlightedSpan is a piece of the given text, highlighted when it matches.
    public init(_ text: String, isMatch: Bool = false) {
        self.text = text
        self.isMatch = isMatch
    }
}

/// SearchResultRow is a hit of the search: a title, then a grey line, the passage found with the
/// words of the query highlighted, or the place of the hit.
public struct SearchResultRow: View {
    let title: String
    let detail: [HighlightedSpan]
    let isSelected: Bool
    @Environment(\.theme) private var theme

    /// SearchResultRow shows a hit of the given title above the given detail.
    public init(title: String, detail: [HighlightedSpan] = [], isSelected: Bool = false) {
        self.title = title
        self.detail = detail
        self.isSelected = isSelected
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.hairline) {
            Text(title)
                .textStyle(.heading, tone: .primary, weight: .medium)
                .lineLimit(1)
            if !detail.isEmpty {
                Text(highlighted)
                    .textStyle(.subtitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SidebarSelection(isSelected: isSelected))
    }

    private var highlighted: AttributedString {
        detail.reduce(into: AttributedString()) { text, span in
            var piece = AttributedString(span.text)
            if span.isMatch {
                piece.backgroundColor = theme.highlight
                piece.foregroundColor = theme.textPrimary
            }
            text += piece
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct SearchResultRowPreview: View {
    var body: some View {
        VStack(spacing: Spacing.hairline) {
            SectionLabel("Sessions")
            SearchResultRow(
                title: "Auth in a middleware", detail: [HighlightedSpan("api · feat/auth-middleware")], isSelected: true
            )
            SectionLabel("In conversations")
            SearchResultRow(
                title: "Fix the Stripe webhooks",
                detail: [
                    HighlightedSpan("“…check the signature in a "), HighlightedSpan("middleware", isMatch: true),
                    HighlightedSpan(" of its own…”"),
                ])
        }
    }
}

#Preview("Light") { SearchResultRowPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { SearchResultRowPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
// swiftlint:enable design_system_text
