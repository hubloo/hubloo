import SwiftUI

/// EditableTextRole is what a text edited in place is on its page.
public enum EditableTextRole: Sendable {
    /// The title of the page, on one line.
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
/// the same style, Return or leaving the field keeps what was typed, Escape gives it up. Left empty,
/// it shows its placeholder in grey, which a click fills.
public struct EditableText: View {
    let text: String
    let placeholder: String
    let role: EditableTextRole
    let keepsEditing: Bool
    let fillsWidth: Bool
    let onCommit: (String) -> Void
    let onEnd: () -> Void
    @State private var isEditing: Bool
    @State private var draft: String
    @FocusState private var isFocused: Bool

    /// The given text, or placeholder while it is empty. startsEditing opens its field at once, its
    /// text selected; keepsEditing leaves the field open, and empty, after Return, for a list that
    /// grows; fillsWidth false leaves the room past its text to what stands right after it. onCommit
    /// gets what the user kept, trimmed, when it changed, an empty text included; onEnd runs as the
    /// field closes.
    public init(
        _ text: String, placeholder: String, role: EditableTextRole = .text, startsEditing: Bool = false,
        keepsEditing: Bool = false, fillsWidth: Bool = true, onEnd: @escaping () -> Void = {},
        onCommit: @escaping (String) -> Void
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
                .onExitCommand(perform: end)
                .onChange(of: isFocused) { _, focused in
                    // Escape and Return closed the field already.
                    if !focused, isEditing { leave() }
                }
                .onAppear { isFocused = true }
        } else {
            Button(action: startEditing) {
                Text(text.isEmpty ? placeholder : text)
                    .textStyle(role.style, tone: text.isEmpty ? .secondary : .primary, weight: weight)
                    .lineLimit(role == .text ? nil : 1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private var weight: Font.Weight { text.isEmpty && role != .title ? .regular : role.weight }

    private var field: some View {
        TextField(text: $draft, prompt: Text(placeholder), axis: role == .text ? .vertical : .horizontal) {
            Text(placeholder)
        }
    }

    private func startEditing() {
        draft = text
        isEditing = true
    }

    private func submit() {
        commit()
        guard keepsEditing, !draft.isEmpty else { return end() }
        draft = ""
        isFocused = true
    }

    private func leave() {
        commit()
        end()
    }

    private func end() {
        isEditing = false
        onEnd()
    }

    private func commit() {
        if let kept = Self.kept(draft, from: text) { onCommit(kept) }
    }

    /// The text to keep from what was typed, trimmed; nil when unchanged.
    nonisolated static func kept(_ draft: String, from text: String) -> String? {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == text ? nil : trimmed
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct EditableTextPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            EditableText("Share a ride", placeholder: "New task", role: .title) { _ in }
            EditableText("A rider shares a ride live with a friend.", placeholder: "Add a description…") { _ in }
            EditableText("", placeholder: "Add a criterion…", keepsEditing: true) { _ in }
        }
    }
}

#Preview("Light") { EditableTextPreview().previewSurface(.light, width: Size.chatMinimum) }

#Preview("Dark") { EditableTextPreview().previewSurface(.dark, width: Size.chatMinimum) }
// swiftlint:enable design_system_text
