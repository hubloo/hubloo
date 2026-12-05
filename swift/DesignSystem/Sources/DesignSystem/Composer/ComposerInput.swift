import SwiftUI

/// ComposerKey is a key of the composer its owner may take before the text does.
public enum ComposerKey: Sendable, Equatable {
    /// Return without ⇧ nor ⌥, which send rather than break the line.
    case submit
    /// Escape.
    case escape
    /// ↑.
    case upArrow
    /// ↓.
    case downArrow
    /// ⇧Tab.
    case backtab

    #if canImport(AppKit)
        /// The key of the command the text view is about to run, given the modifiers held: nil
        /// for a command the text keeps, such as a line break or a move of the caret sideways.
        static func key(for command: Selector, modifiers: NSEvent.ModifierFlags) -> ComposerKey? {
            switch command {
            case #selector(NSResponder.insertNewline(_:)):
                modifiers.isDisjoint(with: [.shift, .option]) ? .submit : nil
            case #selector(NSResponder.cancelOperation(_:)): .escape
            case #selector(NSResponder.moveUp(_:)): .upArrow
            case #selector(NSResponder.moveDown(_:)): .downArrow
            case #selector(NSResponder.insertBacktab(_:)): .backtab
            default: nil
            }
        }
    #endif
}

/// ComposerInputMetrics sizes the text of the composer: one line when empty, growing with its text
/// up to a number of lines, then scrolling.
public enum ComposerInputMetrics {
    /// The most lines the text shows before it scrolls.
    public static let maxLines = 12

    /// The height of the text given the height its lines take, between one line and maxLines.
    static func height(content: CGFloat, lineHeight: CGFloat, maxLines: Int = maxLines) -> CGFloat {
        min(max(content, lineHeight), lineHeight * CGFloat(maxLines)).rounded(.up)
    }
}

#if canImport(AppKit)
    import AppKit
    import UniformTypeIdentifiers

    /// ComposerImageTypes are the types of the pasteboard an image comes in: a file, or the image
    /// itself.
    public enum ComposerImageTypes {
        /// The types of the images themselves, the most faithful first.
        public static let images: [NSPasteboard.PasteboardType] = [
            .png, NSPasteboard.PasteboardType(UTType.jpeg.identifier),
            NSPasteboard.PasteboardType(UTType.heic.identifier), NSPasteboard.PasteboardType(UTType.gif.identifier),
            NSPasteboard.PasteboardType(UTType.webP.identifier), .tiff,
        ]
        /// Every type an image comes in.
        public static let all: [NSPasteboard.PasteboardType] = [.fileURL] + images
    }

    /// ComposerImages is how the owner of the composer takes the images of a paste or a drop. Each
    /// returns whether it took any; a pasteboard it does not take is left to the text.
    public struct ComposerImages {
        /// Whether a dragged pasteboard holds images the owner would take, read from its types alone:
        /// the drag over the text shows a copy.
        let holds: @MainActor (NSPasteboard) -> Bool
        /// Takes the images of a paste.
        let paste: @MainActor (NSPasteboard) -> Bool
        /// Takes the images of a drop.
        let drop: @MainActor (NSPasteboard) -> Bool

        public init(
            holds: @escaping @MainActor (NSPasteboard) -> Bool, paste: @escaping @MainActor (NSPasteboard) -> Bool,
            drop: @escaping @MainActor (NSPasteboard) -> Bool
        ) {
            self.holds = holds
            self.paste = paste
            self.drop = drop
        }
    }

    /// The text of the composer, in a text view of AppKit: the caret moves and the keys type at
    /// the same cost whatever the length of the text, which grows the field up to maxLines lines
    /// then scrolls, following the caret. The owner takes the keys it wants (onKey returns whether
    /// it did), a paste before the text does (onPaste returns whether it kept the text), and the
    /// images of a paste or a drop (images). In a bubble of the composer, the presses beside, above
    /// or below the text land in it (CaretZone).
    public struct ComposerInput: NSViewRepresentable {
        @Binding var text: String
        @Binding var isFocused: Bool
        let placeholder: String
        let regainsFocus: Bool
        let onKey: @MainActor (ComposerKey) -> Bool
        let onPaste: @MainActor (String) -> Bool
        let images: ComposerImages?
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.zoom) private var zoom
        @Environment(\.composerTextLink) private var link

        /// The text field of the composer, bound to text, holding the focus while isFocused. With
        /// regainsFocus, it takes the focus back each time its window takes the keys again, unless
        /// the user left the focus in another text or on a selection (InputScrollView.regainsFocus).
        public init(
            _ placeholder: String, text: Binding<String>, isFocused: Binding<Bool>, regainsFocus: Bool = false,
            onKey: @escaping @MainActor (ComposerKey) -> Bool = { _ in false },
            onPaste: @escaping @MainActor (String) -> Bool = { _ in false },
            images: ComposerImages? = nil
        ) {
            self.placeholder = placeholder
            _text = text
            _isFocused = isFocused
            self.regainsFocus = regainsFocus
            self.onKey = onKey
            self.onPaste = onPaste
            self.images = images
        }

        public func makeCoordinator() -> Coordinator {
            Coordinator()
        }

        public func makeNSView(context: Context) -> InputScrollView {
            let view = InputScrollView()
            view.textView.delegate = context.coordinator
            view.textView.input = context.coordinator
            context.coordinator.view = view
            context.coordinator.owner = self
            // The drags the text lets in follow its readable types, which hold the images once it
            // has an owner that takes them.
            view.textView.updateDragTypeRegistration()
            return view
        }

        public func updateNSView(_ view: InputScrollView, context: Context) {
            let coordinator = context.coordinator
            coordinator.owner = self
            let textView = view.textView
            // Setting a font or a color restyles the whole text: only a new theme or zoom does it.
            let style = InputStyle(
                placeholder: placeholder, text: theme.textPrimary, hint: theme.textSecondary, zoom: zoom)
            if style != coordinator.style {
                let isNewZoom = coordinator.style.map { $0.zoom != zoom } ?? false
                coordinator.style = style
                textView.apply(style)
                if isNewZoom { view.fontDidChange() }
            }
            // The text the view sent is the text it holds: compared to it, the binding costs
            // nothing on each key.
            if text != coordinator.sentText {
                coordinator.replaceText(with: text)
            }
            if textView.isEditable != isEnabled {
                textView.isEditable = isEnabled
            }
            view.regainsFocus = regainsFocus
            link?.view = view
            if isFocused, !textView.isFirstResponder {
                view.requestFocus()
            }
        }

        public func sizeThatFits(_ proposal: ProposedViewSize, nsView view: InputScrollView, context: Context)
            -> CGSize?
        {
            guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
            return CGSize(width: width, height: view.height(forWidth: width))
        }

        /// Coordinator carries the text and the keys of the text view to the binding and the owner.
        @MainActor
        public final class Coordinator: NSObject, NSTextViewDelegate {
            var owner: ComposerInput?
            weak var view: InputScrollView?
            /// The text the binding last received from the view, or gave it.
            var sentText = ""
            /// The colors and the placeholder the view was given last.
            var style: InputStyle?

            private var isReplacing = false

            /// Puts text in the view, the caret at its end, as one change the user may undo.
            func replaceText(with text: String) {
                guard let textView = view?.textView else { return }
                isReplacing = true
                defer { isReplacing = false }
                let whole = NSRange(location: 0, length: (textView.string as NSString).length)
                if textView.shouldChangeText(in: whole, replacementString: text) {
                    textView.replaceCharacters(in: whole, with: text)
                    textView.didChangeText()
                }
                sentText = text
                let end = NSRange(location: (text as NSString).length, length: 0)
                textView.setSelectedRange(end)
                view?.textDidChange()
                textView.scrollRangeToVisible(end)
            }

            public func textDidChange(_ notification: Notification) {
                view?.textDidChange()
                guard !isReplacing, let textView = view?.textView else { return }
                // The text of the view is bridged from AppKit: made native once here, it is read
                // and compared at the speed of Swift on each key rather than through the bridge.
                let text = Self.nativeString(textView.string as NSString)
                sentText = text
                owner?.text = text
            }

            /// A Swift string holding the characters of string, copied at once rather than one by one.
            static func nativeString(_ string: NSString) -> String {
                let length = string.length
                guard length > 0 else { return "" }
                var characters = [unichar](repeating: 0, count: length)
                string.getCharacters(&characters, range: NSRange(location: 0, length: length))
                return String(decoding: characters, as: UTF16.self)
            }

            public func textView(_ textView: NSTextView, doCommandBy command: Selector) -> Bool {
                if command == #selector(NSResponder.insertTab(_:)) {
                    // Tab leaves the text, as in any field, rather than writes a tab.
                    textView.window?.selectNextKeyView(nil)
                    return true
                }
                let modifiers = NSApp.currentEvent?.modifierFlags ?? []
                guard let key = ComposerKey.key(for: command, modifiers: modifiers), let owner else { return false }
                return owner.onKey(key)
            }

            func paste(_ string: String) -> Bool {
                owner?.onPaste(string) ?? false
            }

            /// Whether the owner takes images at all.
            var acceptsImages: Bool { owner?.images != nil }

            func holdsImages(_ pasteboard: NSPasteboard) -> Bool {
                owner?.images?.holds(pasteboard) ?? false
            }

            func pasteImages(from pasteboard: NSPasteboard) -> Bool {
                owner?.images?.paste(pasteboard) ?? false
            }

            func dropImages(from pasteboard: NSPasteboard) -> Bool {
                owner?.images?.drop(pasteboard) ?? false
            }

            /// focusChanged tells the owner every change, even one its binding already reads: the
            /// composer of a chat not active reads false while its text holds the focus, and would
            /// ask for it again once active had it not learnt the text lost it.
            func focusChanged(_ isFocused: Bool) {
                owner?.isFocused = isFocused
            }
        }
    }

    /// InputScrollView scrolls the text of the composer once it outgrows its most lines.
    public final class InputScrollView: NSScrollView {
        let textView = InputTextView()
        /// Whether a request for the focus waits for the window to take the keys.
        private(set) var isFocusPending = false
        /// Whether the text takes the focus back each time its window takes the keys again, as the
        /// user comes back from another window or app: unless the focus was left in another text
        /// being edited, or on a view that keeps it (FocusKeeping), which keep it. A text that stops
        /// regaining it, as its chat stops being the active one, drops a request still waiting.
        var regainsFocus = false {
            didSet {
                if oldValue, !regainsFocus { isFocusPending = false }
            }
        }
        /// The width and the height measured last, kept until the text or the width changes.
        private var measured: (width: CGFloat, height: CGFloat)?

        init() {
            super.init(frame: .zero)
            drawsBackground = false
            borderType = .noBorder
            hasVerticalScroller = true
            hasHorizontalScroller = false
            autohidesScrollers = true
            scrollerStyle = .overlay
            documentView = textView
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        /// Gives the text the focus of its window, at once if the view is in a window that shows no
        /// sheet, else once it is. A window that does not take the keys yet, as when the app
        /// launches or another window is in front, gets the text its focus all the same, and
        /// again as it becomes key unless another view took it meanwhile; the window is never
        /// brought forward, so no other window loses the keys.
        func requestFocus() {
            isFocusPending = true
            guard let window, window.attachedSheet == nil else { return }
            window.makeFirstResponder(textView)
            if window.isKeyWindow { isFocusPending = false }
        }

        override public func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            guard let window else { return }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
        }

        override public func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidBecomeKey), name: NSWindow.didBecomeKeyNotification, object: window)
            if isFocusPending { requestFocus() }
        }

        /// Ends a request for the focus as the window takes the keys, its sheet closed, or takes the
        /// focus back when the text regains it. A text that regains the focus takes it from any view
        /// but those that keep it; any other gives it up, once requested, to the view that took it
        /// meanwhile.
        @objc private func windowDidBecomeKey(_ notification: Notification) {
            guard let window, window.attachedSheet == nil else { return }
            let wasPending = isFocusPending
            isFocusPending = false
            let holder = window.firstResponder
            let takes =
                regainsFocus
                ? textView.isEditable && !Self.keepsFocus(holder, from: textView)
                : wasPending && (holder == nil || holder === window || holder === textView)
            if takes {
                window.makeFirstResponder(textView)
            } else if wasPending, holder !== textView {
                // The view that took the focus keeps it; the owner learns the text does not hold it.
                textView.input?.focusChanged(false)
            }
        }

        /// Drops the height measured, the lines taking another height, and asks SwiftUI to size the
        /// view again.
        func fontDidChange() {
            measured = nil
            invalidateIntrinsicContentSize()
        }

        /// Drops the height measured, and asks SwiftUI to size the view again when it changes.
        func textDidChange() {
            guard let measured else { return }
            self.measured = nil
            if height(forWidth: measured.width) != measured.height { invalidateIntrinsicContentSize() }
        }

        /// The height of the text laid out at width, from one line to the most. The lines are laid
        /// out only down to the most the view shows, so a long text costs no more than a short one.
        func height(forWidth width: CGFloat) -> CGFloat {
            if let measured, measured.width == width { return measured.height }
            let lineHeight = textView.lineHeight
            guard let layoutManager = textView.layoutManager, let container = textView.textContainer else {
                return lineHeight
            }
            // The container follows the width of the text view, which the scroll view gives it.
            if textView.frame.width != width {
                textView.setFrameSize(CGSize(width: width, height: textView.frame.height))
            }
            let most = lineHeight * CGFloat(ComposerInputMetrics.maxLines)
            layoutManager.ensureLayout(
                forBoundingRect: CGRect(x: 0, y: 0, width: width, height: most + lineHeight), in: container)
            let content = layoutManager.usedRect(for: container).height
            let height = ComposerInputMetrics.height(content: content, lineHeight: lineHeight)
            measured = (width, height)
            return height
        }
    }
#else
    /// The text of the composer: a field growing up to maxLines lines.
    public struct ComposerInput: View {
        @Binding var text: String
        @Binding var isFocused: Bool
        let placeholder: String
        @FocusState private var hasFocus: Bool

        /// The text field of the composer, bound to text; the keys and pastes are the system's.
        public init(
            _ placeholder: String, text: Binding<String>, isFocused: Binding<Bool>,
            onKey: @escaping @MainActor (ComposerKey) -> Bool = { _ in false },
            onPaste: @escaping @MainActor (String) -> Bool = { _ in false }
        ) {
            self.placeholder = placeholder
            _text = text
            _isFocused = isFocused
        }

        public var body: some View {
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .textStyle(.text)
                .lineLimit(1...ComposerInputMetrics.maxLines)
                .focused($hasFocus)
                .onChange(of: isFocused, initial: true) { _, focused in hasFocus = focused }
                .onChange(of: hasFocus) { _, focused in isFocused = focused }
        }
    }
#endif
