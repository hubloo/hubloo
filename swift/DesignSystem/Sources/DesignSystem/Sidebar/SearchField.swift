import SwiftUI

#if canImport(AppKit)
    import AppKit
#endif

/// SearchFieldKey is a key the field of a search hands its screen before its text takes it.
public enum SearchFieldKey: Equatable, Sendable {
    /// Return.
    case submit
    /// ↑.
    case upArrow
    /// ↓.
    case downArrow
}

/// SearchField is the field of the search view and of the folder menu: a magnifying glass and the
/// text on a light fill, without a border, and a button that clears the text while it holds some.
///
/// The text is a field of AppKit, which tells each change to onChange rather than through a
/// binding: a binding written at each key would have SwiftUI update the views that hold it, and lay
/// out the window around them. A key thus changes no state of SwiftUI, but for the first one and the
/// last, which show and hide the button; it draws the field alone.
public struct SearchField: View {
    let placeholder: String
    let text: String
    @Binding var isFocused: Bool
    let onKey: @MainActor (SearchFieldKey) -> Bool
    let onChange: @MainActor (String) -> Void
    @State private var model: SearchFieldModel
    @Environment(\.theme) private var theme

    /// SearchField starts with text, showing placeholder while it is empty, and tells onChange the
    /// text as the user types it. It holds the caret while isFocused, which the screen sets to give
    /// it the focus, as ⌘K does; onKey takes the keys it wants before the text, returning whether
    /// it did.
    public init(
        _ placeholder: String, text: String = "", isFocused: Binding<Bool>,
        onKey: @escaping @MainActor (SearchFieldKey) -> Bool = { _ in false },
        onChange: @escaping @MainActor (String) -> Void
    ) {
        self.placeholder = placeholder
        self.text = text
        _isFocused = isFocused
        self.onKey = onKey
        self.onChange = onChange
        _model = State(initialValue: SearchFieldModel(hasText: !text.isEmpty))
    }

    public var body: some View {
        HStack(spacing: Spacing.xs) {
            Image(.search)
                .iconSize(.medium)
                .foregroundStyle(theme.textSecondary)
            SearchFieldInput(
                placeholder: placeholder, text: text, isFocused: $isFocused, model: model, onKey: onKey,
                onChange: onChange)
            if model.hasText {
                Button {
                    model.clear()
                } label: {
                    Image(.clear)
                        .iconSize(.small)
                        .foregroundStyle(theme.textSecondary)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(LocalizedStringResource("Clear", bundle: #bundle))
                .accessibilityLabel(LocalizedStringResource("Clear", bundle: #bundle))
            }
        }
        .padding(.vertical, Spacing.xs)
        .padding(.horizontal, Spacing.sm)
        .background(theme.fill, in: .rect(cornerRadius: Radius.small))
    }
}

/// SearchFieldModel is what the views of a SearchField share: whether its text holds something,
/// which changes as the first character comes and the last one goes, not at each key.
@MainActor @Observable
final class SearchFieldModel {
    /// hasText says the field holds text: the button that clears it shows.
    private(set) var hasText: Bool
    #if canImport(AppKit)
        /// The field of the text, once made.
        @ObservationIgnored weak var field: SearchTextField?
    #else
        /// Empties the text of the field.
        @ObservationIgnored var empty: (@MainActor () -> Void)?
    #endif

    init(hasText: Bool) {
        self.hasText = hasText
    }

    /// textChanged follows the text of the field.
    func textChanged(_ text: String) {
        if text.isEmpty == hasText { hasText = !text.isEmpty }
    }

    /// clear empties the text of the field, which tells its screen as a key does. A field being
    /// edited empties through its editor, so the user may undo it.
    func clear() {
        #if canImport(AppKit)
            guard let field else { return }
            if let editor = field.currentEditor() as? NSTextView {
                let whole = NSRange(location: 0, length: (editor.string as NSString).length)
                if editor.shouldChangeText(in: whole, replacementString: "") {
                    editor.replaceCharacters(in: whole, with: "")
                    editor.didChangeText()
                }
            } else {
                field.stringValue = ""
                NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
            }
        #else
            empty?()
        #endif
    }
}

#if canImport(AppKit)
    /// SearchFieldInput puts the SearchTextField of a SearchField in SwiftUI, as high as a line of
    /// its text, as wide as SwiftUI proposes.
    private struct SearchFieldInput: NSViewRepresentable {
        let placeholder: String
        let text: String
        @Binding var isFocused: Bool
        let model: SearchFieldModel
        let onKey: @MainActor (SearchFieldKey) -> Bool
        let onChange: @MainActor (String) -> Void
        @Environment(\.theme) private var theme
        @Environment(\.zoom) private var zoom

        func makeCoordinator() -> Coordinator {
            Coordinator()
        }

        func makeNSView(context: Context) -> SearchTextField {
            let field = SearchTextField()
            field.stringValue = text
            field.delegate = context.coordinator
            let coordinator = context.coordinator
            field.onFocusChange = { [weak coordinator] in coordinator?.focusChanged($0) }
            model.field = field
            return field
        }

        func updateNSView(_ field: SearchTextField, context: Context) {
            context.coordinator.owner = self
            field.style(
                placeholder: placeholder, text: NSColor(theme.textPrimary), hint: NSColor(theme.textSecondary),
                zoom: zoom)
            if isFocused, !field.isEditing { field.focus() }
        }

        static func dismantleNSView(_ field: SearchTextField, coordinator: Coordinator) {
            // The field leaving its window ends its editing, which no screen being taken down hears.
            field.onFocusChange = nil
            coordinator.owner = nil
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView field: SearchTextField, context: Context) -> CGSize? {
            let natural = field.intrinsicContentSize
            return CGSize(width: proposal.width ?? natural.width, height: natural.height)
        }

        /// Coordinator carries the text, the keys and the focus of the field to its owner.
        @MainActor
        final class Coordinator: NSObject, NSTextFieldDelegate {
            var owner: SearchFieldInput?

            func controlTextDidChange(_ notification: Notification) {
                guard let field = notification.object as? NSTextField, let owner else { return }
                let text = field.stringValue
                owner.model.textChanged(text)
                owner.onChange(text)
            }

            func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
                if command == #selector(NSResponder.cancelOperation(_:)) {
                    // Escape goes to the views around the field, as a popover that closes, rather
                    // than ask the text for its completions.
                    control.nextResponder?.tryToPerform(command, with: nil)
                    return true
                }
                guard let key = SearchFieldKey(command: command), let owner else { return false }
                return owner.onKey(key)
            }

            func focusChanged(_ isFocused: Bool) {
                guard let owner, owner.isFocused != isFocused else { return }
                owner.isFocused = isFocused
            }
        }
    }

    extension SearchFieldKey {
        /// The key of the command the field editor is about to run, nil for one the text keeps.
        init?(command: Selector) {
            switch command {
            case #selector(NSResponder.insertNewline(_:)): self = .submit
            case #selector(NSResponder.moveUp(_:)): self = .upArrow
            case #selector(NSResponder.moveDown(_:)): self = .downArrow
            default: return nil
            }
        }
    }
#else
    /// SearchFieldInput is the text of a SearchField; the keys are the system's.
    private struct SearchFieldInput: View {
        let placeholder: String
        let text: String
        @Binding var isFocused: Bool
        let model: SearchFieldModel
        let onKey: @MainActor (SearchFieldKey) -> Bool
        let onChange: @MainActor (String) -> Void
        @State private var typed: String?
        @FocusState private var hasFocus: Bool

        var body: some View {
            TextField(placeholder, text: Binding(get: { typed ?? text }, set: { typed = $0 }))
                .textFieldStyle(.plain)
                .textStyle(.heading, tone: .primary, weight: .regular)
                .focused($hasFocus)
                .onSubmit { _ = onKey(.submit) }
                .onChange(of: typed) { _, typed in
                    guard let typed else { return }
                    model.textChanged(typed)
                    onChange(typed)
                }
                .onChange(of: isFocused, initial: true) { _, focused in hasFocus = focused }
                .onChange(of: hasFocus) { _, focused in isFocused = focused }
                .onAppear { model.empty = { typed = "" } }
        }
    }
#endif

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct SearchFieldPreview: View {
    @State private var isFocused = false

    var body: some View {
        VStack(spacing: Spacing.s) {
            SearchField("Search", text: "middleware", isFocused: $isFocused) { _ in }
            SearchField("Search or paste a path…", isFocused: .constant(false)) { _ in }
        }
    }
}

#Preview("Light") { SearchFieldPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { SearchFieldPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
// swiftlint:enable design_system_text
