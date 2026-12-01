import SwiftUI

#if canImport(AppKit)
    import AppKit

    /// PickerSearchField is the search of the model picker: a magnifying glass and a field of AppKit
    /// on a light fill. The field takes the focus as soon as it is in a window and keeps it while the
    /// picker is open; the keys that move through the picker reach onKey before its text, which
    /// returns whether it took them.
    struct PickerSearchField: View {
        let placeholder: String
        @Binding var text: String
        let onKey: @MainActor (PickerKey) -> Bool
        @Environment(\.theme) private var theme

        init(_ placeholder: String, text: Binding<String>, onKey: @escaping @MainActor (PickerKey) -> Bool) {
            self.placeholder = placeholder
            _text = text
            self.onKey = onKey
        }

        var body: some View {
            HStack(spacing: Spacing.xs) {
                Image(.search)
                    .iconSize(.small)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
                SearchTextFieldView(placeholder: placeholder, text: $text, onKey: onKey)
            }
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.s)
            .background(theme.fill, in: .rect(cornerRadius: Radius.tight))
        }
    }

    /// SearchTextFieldView puts a SearchTextField in SwiftUI.
    private struct SearchTextFieldView: NSViewRepresentable {
        let placeholder: String
        @Binding var text: String
        let onKey: @MainActor (PickerKey) -> Bool
        @Environment(\.theme) private var theme
        @Environment(\.zoom) private var zoom

        func makeCoordinator() -> SearchTextField.Coordinator {
            SearchTextField.Coordinator()
        }

        func makeNSView(context: Context) -> SearchTextField {
            let field = SearchTextField()
            field.delegate = context.coordinator
            return field
        }

        func updateNSView(_ field: SearchTextField, context: Context) {
            context.coordinator.onText = { text = $0 }
            context.coordinator.onKey = onKey
            if field.stringValue != text { field.stringValue = text }
            field.style(
                placeholder: placeholder, text: NSColor(theme.textPrimary), hint: NSColor(theme.textSecondary),
                zoom: zoom)
        }
    }

    /// SearchTextField is the field of the search of the picker, without border nor background.
    final class SearchTextField: NSTextField {
        /// FieldStyle is the placeholder, the colors and the zoom of the field.
        private struct FieldStyle: Equatable {
            let placeholder: String
            let text: NSColor
            let hint: NSColor
            let zoom: Zoom
        }

        /// The placeholder and the colors the field was given last.
        private var styled: FieldStyle?

        init() {
            super.init(frame: .zero)
            isBordered = false
            isBezeled = false
            drawsBackground = false
            focusRingType = .none
            usesSingleLineMode = true
            lineBreakMode = .byTruncatingTail
            cell?.isScrollable = true
            cell?.wraps = false
            font = .systemFont(ofSize: TextStyle.heading.size)
            setContentHuggingPriority(.defaultLow, for: .horizontal)
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The picker opens on its search: typing searches at once. The popover may hand the
            // focus to another control as it shows, so the search takes it back once it is shown.
            window?.makeFirstResponder(self)
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, currentEditor() == nil else { return }
                window.makeFirstResponder(self)
            }
        }

        /// Draws the text and the placeholder in the given colors, which VoiceOver reads too, in the
        /// size of the headings at zoom.
        func style(placeholder: String, text: NSColor, hint: NSColor, zoom: Zoom) {
            let style = FieldStyle(placeholder: placeholder, text: text, hint: hint, zoom: zoom)
            guard style != styled else { return }
            styled = style
            let font = NSFont.systemFont(ofSize: TextStyle.heading.size(at: zoom))
            self.font = font
            textColor = text
            placeholderAttributedString = NSAttributedString(
                string: placeholder, attributes: [.font: font, .foregroundColor: hint])
            setAccessibilityLabel(placeholder)
        }

        /// Coordinator carries the text and the keys of the field to its owner.
        @MainActor
        final class Coordinator: NSObject, NSTextFieldDelegate {
            var onText: (@MainActor (String) -> Void)?
            var onKey: (@MainActor (PickerKey) -> Bool)?

            func controlTextDidChange(_ notification: Notification) {
                guard let field = notification.object as? NSTextField else { return }
                onText?(field.stringValue)
            }

            func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
                guard let key = PickerKey(command: command, in: textView), let onKey else { return false }
                return onKey(key)
            }
        }
    }

    extension PickerKey {
        /// The key of the command the field is about to run; → only with the caret at the end of
        /// the text, where it would do nothing; nil for a command the text keeps.
        init?(command: Selector, in textView: NSTextView) {
            switch command {
            case #selector(NSResponder.moveUp(_:)): self = .upArrow
            case #selector(NSResponder.moveDown(_:)): self = .downArrow
            case #selector(NSResponder.moveLeft(_:)): self = .leftArrow
            case #selector(NSResponder.moveRight(_:)):
                let selection = textView.selectedRange()
                guard selection.length == 0, selection.location == (textView.string as NSString).length else {
                    return nil
                }
                self = .rightArrow
            case #selector(NSResponder.insertNewline(_:)): self = .enter
            case #selector(NSResponder.insertTab(_:)): self = .tab
            case #selector(NSResponder.insertBacktab(_:)): self = .backtab
            case #selector(NSResponder.cancelOperation(_:)): self = .escape
            default: return nil
            }
        }
    }
#else
    /// PickerSearchField is the search of the model picker; the keys are the system's.
    struct PickerSearchField: View {
        let placeholder: String
        @Binding var text: String
        @Environment(\.theme) private var theme

        init(_ placeholder: String, text: Binding<String>, onKey: @escaping @MainActor (PickerKey) -> Bool) {
            self.placeholder = placeholder
            _text = text
        }

        var body: some View {
            HStack(spacing: Spacing.xs) {
                Image(.search)
                    .iconSize(.small)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .textStyle(.heading, tone: .primary, weight: .regular)
            }
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.s)
            .background(theme.fill, in: .rect(cornerRadius: Radius.tight))
        }
    }
#endif
