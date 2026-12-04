#if canImport(AppKit)
    import AppKit
    import SwiftUI

    /// InputStyle is what the text of the composer draws its text and placeholder with.
    struct InputStyle: Equatable {
        let placeholder: String
        let text: Color
        let hint: Color
        /// The zoom the font of the text follows.
        var zoom = Zoom.actualSize
    }

    /// InputTextView is the text view of the composer: plain text, its pastes offered to the
    /// composer first, the images of a paste or a drop too.
    public final class InputTextView: NSTextView {
        weak var input: ComposerInput.Coordinator?
        /// The pasteboard a paste reads: the general one, but in tests.
        public var pasteboard = NSPasteboard.general
        /// What the view shows while it holds no text.
        var placeholder: NSAttributedString? {
            didSet {
                if placeholder != oldValue, string.isEmpty { needsDisplay = true }
            }
        }

        init() {
            let storage = NSTextStorage()
            let layoutManager = NSLayoutManager()
            // A long text is laid out only where it shows.
            layoutManager.allowsNonContiguousLayout = true
            storage.addLayoutManager(layoutManager)
            let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
            container.widthTracksTextView = true
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            super.init(frame: .zero, textContainer: container)
            isRichText = false
            importsGraphics = false
            allowsUndo = true
            drawsBackground = false
            textContainerInset = .zero
            isVerticallyResizable = true
            isHorizontallyResizable = false
            autoresizingMask = [.width]
            minSize = .zero
            maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            isAutomaticQuoteSubstitutionEnabled = false
            isAutomaticDashSubstitutionEnabled = false
            isAutomaticTextReplacementEnabled = false
            font = TextStyle.text.nsFont
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override init(frame: NSRect, textContainer: NSTextContainer?) {
            super.init(frame: frame, textContainer: textContainer)
        }

        /// Draws the text and the placeholder with style, which VoiceOver reads too, in the text
        /// style at its zoom.
        func apply(_ style: InputStyle) {
            let font = Zoom.with(style.zoom) { TextStyle.text.nsFont }
            if self.font != font { self.font = font }
            textColor = NSColor(style.text)
            insertionPointColor = NSColor(style.text)
            placeholder = NSAttributedString(
                string: style.placeholder,
                attributes: [.font: font, .foregroundColor: NSColor(style.hint)])
            setAccessibilityLabel(Self.accessibilityName)
            setAccessibilityPlaceholderValue(style.placeholder)
        }

        /// The name VoiceOver gives the field.
        static let accessibilityName = String(localized: "Message", bundle: #bundle)

        override public func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if string.isEmpty, let placeholder {
                placeholder.draw(at: textContainerOrigin)
            }
        }

        override public func didChangeText() {
            super.didChangeText()
            // The placeholder shows or goes as the text empties or fills.
            if (textStorage?.length ?? 0) <= 1 { needsDisplay = true }
        }

        /// The height of a line of the text.
        var lineHeight: CGFloat {
            (layoutManager?.defaultLineHeight(for: font ?? TextStyle.text.nsFont) ?? TextStyle.text.size).rounded(.up)
        }

        var isFirstResponder: Bool { window?.firstResponder === self }

        /// A press in the text of a window in the background puts the caret there too, as it brings
        /// the window forward.
        override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override public func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { input?.focusChanged(true) }
            return became
        }

        override public func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { input?.focusChanged(false) }
            return resigned
        }

        override public func paste(_ sender: Any?) {
            guard isEditable else { return }
            if input?.pasteImages(from: pasteboard) == true { return }
            if !offerPaste() { readSelection(from: pasteboard) }
        }

        override public func pasteAsPlainText(_ sender: Any?) {
            guard isEditable else { return }
            if !offerPaste() { readSelection(from: pasteboard, type: .string) }
        }

        override public func pasteAsRichText(_ sender: Any?) {
            guard isEditable else { return }
            if input?.pasteImages(from: pasteboard) == true { return }
            if !offerPaste() { readSelection(from: pasteboard) }
        }

        /// The types a paste or a drop reads: those of the text, and those of the images the composer
        /// takes, so that Paste is enabled for a screenshot and a dragged image is let in.
        override public var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
            let text = super.readablePasteboardTypes
            guard input?.acceptsImages == true else { return text }
            return text + ComposerImageTypes.all.filter { !text.contains($0) }
        }

        override public func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            holdsImages(sender) ? .copy : super.draggingEntered(sender)
        }

        override public func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            holdsImages(sender) ? .copy : super.draggingUpdated(sender)
        }

        override public func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            holdsImages(sender) || super.prepareForDragOperation(sender)
        }

        override public func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            // A text that takes no edits takes no drop either: the composer is disabled.
            guard isEditable else { return false }
            if holdsImages(sender), input?.dropImages(from: sender.draggingPasteboard) == true { return true }
            return offerDrop(from: sender.draggingPasteboard, source: sender.draggingSource)
                || super.performDragOperation(sender)
        }

        /// Whether a drag from outside the view holds images the composer takes.
        private func holdsImages(_ sender: any NSDraggingInfo) -> Bool {
            isEditable && (sender.draggingSource as AnyObject?) !== self
                && input?.holdsImages(sender.draggingPasteboard) == true
        }

        /// Offers the text of the pasteboard to the composer; returns whether it kept it. What it
        /// kept takes the place of the selected text, as a paste does.
        private func offerPaste() -> Bool {
            guard let string = pasteboard.string(forType: .string), let input, input.paste(string) else { return false }
            if selectedRange().length > 0 { delete(nil) }
            return true
        }

        /// Offers a text dropped on the view to the composer, as a paste; returns whether it kept it.
        /// A text dragged within the view moves there instead.
        func offerDrop(from pasteboard: NSPasteboard, source: Any?) -> Bool {
            guard (source as AnyObject?) !== self, let string = pasteboard.string(forType: .string), let input else {
                return false
            }
            return input.paste(string)
        }
    }

    extension TextStyle {
        /// The font of the style for AppKit.
        var nsFont: NSFont {
            let weight: NSFont.Weight =
                switch self.weight {
                case .bold: .bold
                case .semibold: .semibold
                default: .regular
                }
            return self == .mono
                ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        }
    }
#endif
