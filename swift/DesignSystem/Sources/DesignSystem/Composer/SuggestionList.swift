import SwiftUI

/// An entry of the "/" list (commands, skills) or the "@" list (files).
public struct Suggestion: Identifiable, Hashable, Sendable {
    /// The identity of the entry.
    public let id: String
    /// The grey symbol of its kind.
    public let symbol: Symbol
    /// The name: "/review", "src/routes/users.ts".
    public let name: String
    /// The grey detail on the right: what the command does, the folder of the file.
    public let detail: String?
    /// Whether the name is code, set in the monospaced style.
    public let mono: Bool

    /// An entry of a suggestion list.
    public init(id: String, symbol: Symbol, name: String, detail: String? = nil, mono: Bool = true) {
        self.id = id
        self.symbol = symbol
        self.name = name
        self.detail = detail
        self.mono = mono
    }
}

/// The list the composer opens above itself for "/" and "@": one layout for both, an icon, a name
/// and a grey detail per row. One row is highlighted, the selected one: the pointer moves the
/// selection through the owner, as the arrow keys do, so the two never disagree.
public struct SuggestionList: View {
    let suggestions: [Suggestion]
    let selectedID: Suggestion.ID?
    let onHighlight: (Suggestion.ID) -> Void
    let onSelect: (Suggestion) -> Void
    @Environment(\.theme) private var theme

    /// The list of the given entries. `onHighlight` reports the row under the pointer, for the
    /// owner to select it; `onSelect` reports a click.
    public init(
        _ suggestions: [Suggestion], selectedID: Suggestion.ID?, onHighlight: @escaping (Suggestion.ID) -> Void,
        onSelect: @escaping (Suggestion) -> Void
    ) {
        self.suggestions = suggestions
        self.selectedID = selectedID
        self.onHighlight = onHighlight
        self.onSelect = onSelect
    }

    public var body: some View {
        if !suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(suggestions) { suggestion in
                    let isHighlighted = selectedID == suggestion.id
                    Button {
                        onSelect(suggestion)
                    } label: {
                        MenuRow(
                            title: suggestion.name, detail: suggestion.detail, mono: suggestion.mono,
                            isHighlighted: isHighlighted,
                            leading: Image(suggestion.symbol)
                                .iconSize(.medium)
                                .foregroundStyle(isHighlighted ? theme.onAccent : theme.textSecondary))
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        if hovering {
                            onHighlight(suggestion.id)
                        }
                    }
                }
            }
            .padding(Spacing.xxs)
            .background(theme.menu, in: .rect(cornerRadius: Radius.well))
            .elevation(.floating)
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private let previewSuggestions = [
    Suggestion(id: "review", symbol: .terminal, name: "/review", detail: "Review the branch"),
    Suggestion(id: "test", symbol: .terminal, name: "/test", detail: "Run the tests"),
    Suggestion(id: "skill", symbol: .book, name: "/pr-workflow", detail: "Skill"),
    Suggestion(id: "file", symbol: .document, name: "users.ts", detail: "src/routes"),
]

private struct SuggestionListPreview: View {
    @State private var selectedID: Suggestion.ID? = "test"

    var body: some View {
        SuggestionList(previewSuggestions, selectedID: selectedID, onHighlight: { selectedID = $0 }, onSelect: { _ in })
    }
}

#Preview("Light") { SuggestionListPreview().previewSurface(.light) }

#Preview("Dark") { SuggestionListPreview().previewSurface(.dark) }
// swiftlint:enable design_system_text
