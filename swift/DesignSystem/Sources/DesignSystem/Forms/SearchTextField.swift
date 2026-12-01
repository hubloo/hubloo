#if canImport(AppKit)
    import AppKit

    /// SearchTextField is the text of a search, without border nor background: the search of the
    /// sidebar and of the folder menu (SearchField) and the search of the model picker
    /// (PickerSearchField).
    ///
    /// It is edited by a field editor of its own, laid out by TextKit 1 (SearchTextFieldCell). The
    /// field editor of the window, laid out by TextKit 2, adds a view for its line at each key,
    /// which tells every view above it that its constraints need an update: SwiftUI takes it for a
    /// change of the size of the field and lays out its whole window again, measuring the least
    /// size of the window too, several times the work of the field itself.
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
        /// Whether the field takes the focus as soon as it is in a window, as the search of a
        /// picker does.
        var focusesWhenShown = false
        /// Whether a request for the focus waits for the field to be in a window.
        private var isFocusPending = false
        /// Told whether the field takes or leaves the focus of its window.
        var onFocusChange: (@MainActor (Bool) -> Void)?

        override static var cellClass: AnyClass? {
            get { SearchTextFieldCell.self }
            set {}
        }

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

        /// isEditing says the field editor edits the field: the caret is in it.
        var isEditing: Bool { currentEditor() != nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            if isFocusPending {
                focus()
            } else if focusesWhenShown {
                // The picker opens on its search: typing searches at once. The popover may hand
                // the focus to another control as it shows, so the search takes it back once it is
                // shown.
                window.makeFirstResponder(self)
                DispatchQueue.main.async { [weak self] in
                    guard let self, let window = self.window, currentEditor() == nil else { return }
                    window.makeFirstResponder(self)
                }
            }
        }

        /// focus puts the caret in the field, at once when it is in a window, else as soon as it
        /// is; the window is never brought forward.
        func focus() {
            guard let window else {
                isFocusPending = true
                return
            }
            isFocusPending = false
            if !isEditing { window.makeFirstResponder(self) }
        }

        /// The field keeps its size as its text changes: SwiftUI gives it its width, and its height
        /// follows its font alone, which style invalidates. A key telling SwiftUI the field may
        /// have grown would have it lay out the window again.
        override func invalidateIntrinsicContentSize() {}

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { onFocusChange?(true) }
            return became
        }

        override func textDidEndEditing(_ notification: Notification) {
            super.textDidEndEditing(notification)
            onFocusChange?(false)
        }

        /// Draws the text and the placeholder in the given colors, which VoiceOver reads too, in the
        /// size of the headings at zoom.
        func style(placeholder: String, text: NSColor, hint: NSColor, zoom: Zoom) {
            let style = FieldStyle(placeholder: placeholder, text: text, hint: hint, zoom: zoom)
            guard style != styled else { return }
            styled = style
            let font = NSFont.systemFont(ofSize: TextStyle.heading.size(at: zoom))
            if font != self.font {
                self.font = font
                super.invalidateIntrinsicContentSize()
            }
            textColor = text
            placeholderAttributedString = NSAttributedString(
                string: placeholder, attributes: [.font: font, .foregroundColor: hint])
            setAccessibilityLabel(placeholder)
        }
    }

    /// SearchTextFieldCell gives its field a field editor of its own, laid out by TextKit 1, which
    /// draws the line itself rather than in a view it adds at each key. A search corrects nothing
    /// the user types.
    final class SearchTextFieldCell: NSTextFieldCell {
        private lazy var editor: NSTextView = {
            let editor = NSTextView(usingTextLayoutManager: false)
            editor.isFieldEditor = true
            editor.isRichText = false
            editor.allowsUndo = true
            editor.isContinuousSpellCheckingEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            return editor
        }()

        override func fieldEditor(for controlView: NSView) -> NSTextView? {
            editor
        }
    }
#endif
