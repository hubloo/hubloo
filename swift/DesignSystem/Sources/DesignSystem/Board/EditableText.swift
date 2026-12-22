import SwiftUI

/// EditableTextRole is what a text edited in place is on its page.
public enum EditableTextRole: Sendable {
    /// The title of the page, on as many lines as it takes, or as its page gives it (lineLimit).
    case title
    /// Running text, on as many lines as it takes.
    case text
    /// The name of a card, on one line.
    case name

    var style: TextStyle { self == .title ? .title : .text }
    var weight: Font.Weight {
        switch self {
        case .title: .bold
        case .text: .regular
        case .name: .semibold
        }
    }
}

/// EditableText is a text of a page the user edits where it stands: a click turns it into a field of
/// the same style, Return, leaving the field or leaving the page keeps what was typed, Escape gives it
/// up. A text that could not be kept comes back in its field. Left empty, it shows its placeholder in
/// grey, which a click fills, with the hover of a QuietButton; a text shows nothing under the pointer.
public struct EditableText: View {
    let text: String
    let placeholder: String
    let role: EditableTextRole
    let keepsEditing: Bool
    let fillsWidth: Bool
    let onCommit: (String) async throws -> Void
    let onEnd: () -> Void
    @State private var isEditing: Bool
    @State private var draft: String
    /// keeping is what was typed while onCommit keeps it, which shows meanwhile; nil otherwise.
    @State private var keeping: String?
    /// takesFocus says the field takes the focus as it opens: not for a text that comes back, the
    /// user being elsewhere already.
    @State private var takesFocus = true
    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @Environment(\.lineLimit) private var lineLimit
    @Environment(\.theme) private var theme

    /// The given text, or placeholder while it is empty. startsEditing opens its field at once, its
    /// text selected; keepsEditing leaves the field open, and empty, after Return, for a list that
    /// grows; fillsWidth false leaves the room past its text to what stands right after it. onCommit
    /// keeps what the user typed, trimmed, when it changed, an empty text included, and throws when it
    /// could not: the field opens again on it. onEnd runs once the text is kept or given up.
    public init(
        _ text: String, placeholder: String, role: EditableTextRole = .text, startsEditing: Bool = false,
        keepsEditing: Bool = false, fillsWidth: Bool = true, onEnd: @escaping () -> Void = {},
        onCommit: @escaping (String) async throws -> Void
    ) {
        self.text = text
        self.placeholder = placeholder
        self.role = role
        self.keepsEditing = keepsEditing
        self.fillsWidth = fillsWidth
        self.onCommit = onCommit
        self.onEnd = onEnd
        _isEditing = State(initialValue: startsEditing)
        _draft = State(initialValue: text)
    }

    public var body: some View {
        if isEditing {
            field
                .textFieldStyle(.plain)
                .textStyle(role.style, tone: .primary, weight: role.weight)
                .focused($isFocused)
                .onSubmit(submit)
                .onExitCommand(perform: close)
                .onChange(of: isFocused) { _, focused in
                    // Escape and Return closed the field already.
                    if !focused, isEditing { leave() }
                }
                .onAppear { if takesFocus { isFocused = true } }
                // A page that goes takes the field with it, which then loses no focus.
                .onDisappear { if isEditing { leave() } }
        } else {
            let text = keeping ?? text
            let isPlaceholderHovered = text.isEmpty && isHovered
            Button(action: startEditing) {
                Text(text.isEmpty ? placeholder : text)
                    .textStyle(
                        role.style, tone: text.isEmpty && !isHovered ? .secondary : .primary, weight: weight(of: text)
                    )
                    .lineLimit(wraps ? nil : 1)
                    .multilineTextAlignment(.leading)
                    .background {
                        // Around the text, which stays where the field opens.
                        RoundedRectangle(cornerRadius: Radius.tight)
                            .fill(isPlaceholderHovered ? theme.hoverFill : .clear)
                            .padding(.horizontal, -Spacing.xs)
                            .padding(.vertical, -Spacing.xxxs)
                    }
                    .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .tracksHover($isHovered)
        }
    }

    /// wraps says a text too long for its line goes on under it.
    private var wraps: Bool { role != .name && lineLimit != 1 }

    private func weight(of text: String) -> Font.Weight {
        text.isEmpty && role != .title ? .regular : role.weight
    }

    private var field: some View {
        TextField(text: $draft, prompt: Text(placeholder), axis: wraps ? .vertical : .horizontal) {
            Text(placeholder)
        }
    }

    private func startEditing() {
        draft = keeping ?? text
        takesFocus = true
        isEditing = true
        // The field takes the place of the text without the pointer leaving it.
        isHovered = false
    }

    private func submit() {
        guard keepsEditing, let typed = Self.kept(draft, from: text, role: role) else { return leave() }
        draft = ""
        isFocused = true
        keep(typed)
    }

    private func leave() {
        guard let typed = Self.kept(draft, from: text, role: role) else { return close() }
        isEditing = false
        keeping = typed
        keep(typed)
    }

    private func close() {
        isEditing = false
        onEnd()
    }

    /// keep has onCommit keep typed, which comes back in the field when it could not, unless the user
    /// types something else there already.
    private func keep(_ typed: String) {
        Task {
            do {
                try await onCommit(typed)
                keeping = nil
                if !isEditing { onEnd() }
            } catch {
                keeping = nil
                guard !isEditing || draft.isEmpty else { return }
                (draft, takesFocus, isEditing) = (typed, false, true)
            }
        }
    }

    /// The text to keep from what was typed, trimmed, a title or a name without the line breaks a
    /// paste brings; nil when unchanged.
    nonisolated static func kept(_ draft: String, from text: String, role: EditableTextRole = .text) -> String? {
        var kept = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if role != .text { kept = kept.split(whereSeparator: \.isNewline).joined(separator: " ") }
        return kept == text ? nil : kept
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct EditableTextPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            EditableText("Share a ride with a friend, live, on the web", placeholder: "New task", role: .title) { _ in }
            EditableText("A rider shares a ride live with a friend.", placeholder: "Add a description…") { _ in }
            EditableText("", placeholder: "Add a criterion…", keepsEditing: true) { _ in }
        }
    }
}

#Preview("Light") { EditableTextPreview().previewSurface(.light, width: Size.chatMinimum) }

#Preview("Dark") { EditableTextPreview().previewSurface(.dark, width: Size.chatMinimum) }
// swiftlint:enable design_system_text
