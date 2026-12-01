import SwiftUI

/// The title of a conversation, edited in place: a click turns it into a field, Return keeps the
/// new title, Escape or leaving the field gives it up. An empty title shows nothing, yet stays
/// clickable. The field takes the style of the title, so the title keeps its size as it is edited.
public struct EditableTitle: View {
    let title: String
    let onCommit: (String) -> Void
    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    /// The given title, which hands a changed, non-empty title to `onCommit`.
    public init(_ title: String, onCommit: @escaping (String) -> Void) {
        self.title = title
        self.onCommit = onCommit
    }

    public var body: some View {
        Group {
            if isEditing {
                TextField(text: $draft) { EmptyView() }
                    .textFieldStyle(.plain)
                    .textStyle(.sectionTitle)
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onExitCommand { isEditing = false }
                    .onChange(of: isFocused) { _, focused in
                        if !focused { isEditing = false }
                    }
            } else {
                Text(title)
                    .textStyle(.sectionTitle)
                    .lineLimit(1)
                    .frame(minWidth: Spacing.xl * 4, minHeight: TextStyle.sectionTitle.size, alignment: .leading)
                    .contentShape(.rect)
                    .onTapGesture(perform: startEditing)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func startEditing() {
        draft = title
        isEditing = true
        isFocused = true
    }

    private func commit() {
        isEditing = false
        if let changed = Self.committedTitle(draft, from: title) {
            onCommit(changed)
        }
    }

    /// The title to keep from what was typed: trimmed, and nil when empty or unchanged.
    nonisolated static func committedTitle(_ draft: String, from title: String) -> String? {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == title ? nil : trimmed
    }
}

#Preview("Light") {
    EditableTitle("Auth in a middleware") { _ in }.previewSurface(.light)
}

#Preview("Dark") {
    EditableTitle("Auth in a middleware") { _ in }.previewSurface(.dark)
}
