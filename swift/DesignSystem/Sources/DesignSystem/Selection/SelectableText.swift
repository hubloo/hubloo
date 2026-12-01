#if os(macOS)
    import AppKit
    import SwiftUI

    /// A text of a message the reader selects as part of the document around it: a drag that
    /// starts in it runs into the texts of its selection group, and Copy copies all it holds. It
    /// lays out and draws with TextKit, so it knows which character lies under the pointer.
    struct SelectableText: View {
        let content: NSAttributedString
        /// Whether long lines wrap at the width offered, rather than run on.
        let wraps: Bool
        let selectionColor: NSColor
        let codeFill: NSColor

        var body: some View {
            SelectableTextHost(content: content, wraps: wraps, selectionColor: selectionColor, codeFill: codeFill)
                .alignmentGuide(.firstTextBaseline) { _ in Self.firstBaseline(of: content) }
        }

        /// Where the first line of content sits, from the top of the text: list markers align
        /// on it.
        static func firstBaseline(of content: NSAttributedString) -> CGFloat {
            guard content.length > 0, let font = content.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            else { return 0 }
            return measurer.defaultBaselineOffset(for: font)
        }

        private static let measurer = NSLayoutManager()
    }

    /// The view of AppKit behind a selectable text.
    private struct SelectableTextHost: NSViewRepresentable {
        let content: NSAttributedString
        let wraps: Bool
        let selectionColor: NSColor
        let codeFill: NSColor
        @Environment(\.textSelectionGroup) private var group
        @Environment(\.selectionPath) private var path
        @Environment(\.selectionJoiner) private var joiner

        /// The group of a text drawn outside any, which selects on its own.
        func makeCoordinator() -> TextSelectionGroup {
            TextSelectionGroup()
        }

        func makeNSView(context: Context) -> SelectableTextView {
            SelectableTextView()
        }

        func updateNSView(_ view: SelectableTextView, context: Context) {
            view.show(content, wraps: wraps, selectionColor: selectionColor, codeFill: codeFill)
            view.join(group ?? context.coordinator, path: path, joiner: joiner)
        }

        static func dismantleNSView(_ view: SelectableTextView, coordinator: TextSelectionGroup) {
            view.leave()
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: SelectableTextView, context: Context) -> CGSize? {
            nsView.size(fitting: proposal.width)
        }
    }

    /// The view of a selectable text: TextKit lays it out at its width, and it draws its part of
    /// the selection of its group under its characters.
    final class SelectableTextView: NSView, SelectionMember {
        private let storage = NSTextStorage()
        private let layoutManager = NSLayoutManager()
        private let container = NSTextContainer()
        private var wraps = true
        private var selectionColor = NSColor.selectedTextBackgroundColor
        private var codeFill = NSColor.clear
        fileprivate var group: TextSelectionGroup?
        private var path: [Int] = []
        /// The sizes measured at the last widths asked, so a layout asking again lays out nothing.
        private var measured: [CGFloat: CGSize] = [:]
        /// The link pressed, opened if the press ends without a drag.
        private var pressedLink: URL?
        private var didDrag = false

        /// The width of the container of a text that does not wrap: wide enough for any line, small
        /// enough to keep the precision of centered lines.
        private static let unbounded: CGFloat = 100_000

        init() {
            super.init(frame: .zero)
            container.lineFragmentPadding = 0
            container.size = NSSize(width: Self.unbounded, height: Self.unbounded)
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override var isFlipped: Bool { true }

        /// The characters of the text the selection of its group holds.
        var selectedRange: NSRange? {
            group?.range(in: path, length: storage.length)
        }
        override var acceptsFirstResponder: Bool { true }

        /// Shows content, laid out again only when it changed.
        func show(_ content: NSAttributedString, wraps: Bool, selectionColor: NSColor, codeFill: NSColor) {
            if self.selectionColor != selectionColor || self.codeFill != codeFill {
                self.selectionColor = selectionColor
                self.codeFill = codeFill
                needsDisplay = true
            }
            guard wraps != self.wraps || !storage.isEqual(to: content) else { return }
            self.wraps = wraps
            storage.setAttributedString(content)
            measured = [:]
            setAccessibilityValue(content.string)
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }

        /// Joins group at path, or tells it the new characters.
        func join(_ group: TextSelectionGroup, path: [Int], joiner: SelectionJoiner) {
            if let old = self.group, old !== group { old.unregister(self) }
            self.group = group
            self.path = path
            group.register(self, path: path, joiner: joiner, text: storage.string)
        }

        /// Leaves the group, the view being taken down.
        func leave() {
            group?.unregister(self)
            group = nil
        }

        /// The size of the text laid out at width, or on unbounded lines.
        func size(fitting width: CGFloat?) -> CGSize {
            let width = wraps ? min(width ?? Self.unbounded, Self.unbounded) : Self.unbounded
            if let size = measured[width] { return size }
            layOut(width: width)
            let used = layoutManager.usedRect(for: container)
            // A centered or trailing line lies away from the left of a wide container: the width is
            // that of the lines, which the narrower view lays out from its left again.
            let size = CGSize(width: ceil(used.width), height: ceil(used.maxY))
            if measured.count > 4 { measured = [:] }
            measured[width] = size
            return size
        }

        private func layOut(width: CGFloat) {
            if container.size.width != width {
                container.size = NSSize(width: width, height: Self.unbounded)
            }
            layoutManager.ensureLayout(for: container)
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            layOut(width: wraps ? max(bounds.width, 1) : Self.unbounded)
            let glyphs = layoutManager.glyphRange(forBoundingRect: dirtyRect, in: container)
            drawCodeFills(in: glyphs)
            if let selected = selectedRange {
                selectionColor.setFill()
                let selectedGlyphs = layoutManager.glyphRange(forCharacterRange: selected, actualCharacterRange: nil)
                layoutManager.enumerateEnclosingRects(
                    forGlyphRange: selectedGlyphs, withinSelectedGlyphRange: selectedGlyphs, in: container
                ) { rect, _ in rect.fill() }
            }
            layoutManager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
        }

        /// Fills the inline code from the ascender to the descender of its font, and as far on each
        /// side, into the room its kerning keeps there.
        private func drawCodeFills(in glyphs: NSRange) {
            let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            codeFill.setFill()
            storage.enumerateAttribute(ReadingText.inlineCode, in: characters) { value, range, _ in
                guard value != nil,
                    let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
                else { return }
                let codeGlyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                layoutManager.enumerateLineFragments(forGlyphRange: codeGlyphs) { fragment, _, _, lineGlyphs, _ in
                    let run = NSIntersectionRange(lineGlyphs, codeGlyphs)
                    guard run.length > 0 else { return }
                    let box = self.layoutManager.boundingRect(forGlyphRange: run, in: self.container)
                    let baseline = fragment.minY + self.layoutManager.location(forGlyphAt: run.location).y
                    // The kerning of the last letter already widens the box on its right.
                    let rect = CGRect(
                        x: box.minX - ReadingText.codeMargin, y: baseline - font.ascender,
                        width: box.width + ReadingText.codeMargin, height: font.ascender - font.descender)
                    NSBezierPath(roundedRect: rect, xRadius: Radius.inlineCode, yRadius: Radius.inlineCode).fill()
                }
            }
        }

        // MARK: SelectionMember

        var selectionFrame: CGRect? {
            guard window != nil else { return nil }
            let frame = convert(bounds, to: nil)
            return CGRect(x: frame.minX, y: -frame.maxY, width: frame.width, height: frame.height)
        }

        func selectionOffset(at point: CGPoint) -> Int {
            offset(at: convert(CGPoint(x: point.x, y: -point.y), from: nil))
        }

        func selectionDidChange() {
            needsDisplay = true
        }

        /// The character boundary closest to point, in the coordinates of the view.
        private func offset(at point: CGPoint) -> Int {
            var fraction: CGFloat = 0
            let index = layoutManager.characterIndex(
                for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
            let used = layoutManager.usedRect(for: container)
            if point.y > used.maxY { return storage.length }
            if point.y < used.minY { return 0 }
            return min(index + (fraction > 0.5 ? 1 : 0), storage.length)
        }

        private func link(at point: CGPoint) -> URL? {
            let index = offset(at: point)
            guard index < storage.length else { return nil }
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            guard
                layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                    .contains(point)
            else { return nil }
            return storage.attribute(ReadingText.link, at: index, effectiveRange: nil) as? URL
        }

        // MARK: Mouse

        override func mouseDown(with event: NSEvent) {
            guard let group else { return }
            window?.makeFirstResponder(self)
            let point = convert(event.locationInWindow, from: nil)
            let offset = offset(at: point)
            didDrag = false
            pressedLink = nil
            switch event.clickCount {
            case 1:
                if event.modifierFlags.contains(.shift), let anchor = group.selection?.anchor {
                    group.select(TextSelection(anchor: anchor, focus: SelectionPoint(path: path, offset: offset)))
                } else {
                    pressedLink = link(at: point)
                    group.begin(at: SelectionPoint(path: path, offset: offset))
                }
            case 2:
                let word = storage.doubleClick(at: min(offset, max(storage.length - 1, 0)))
                select(word)
            default:
                select(NSRange(location: 0, length: storage.length))
            }
        }

        private func select(_ range: NSRange) {
            group?.select(
                TextSelection(
                    anchor: SelectionPoint(path: path, offset: range.location),
                    focus: SelectionPoint(path: path, offset: NSMaxRange(range))))
        }

        override func mouseDragged(with event: NSEvent) {
            guard let group, group.selection != nil else { return }
            didDrag = true
            pressedLink = nil
            let point = event.locationInWindow
            group.drag(to: CGPoint(x: point.x, y: -point.y))
            autoscroll(with: event)
        }

        override func mouseUp(with event: NSEvent) {
            if !didDrag, let link = pressedLink {
                NSWorkspace.shared.open(link)
            }
            pressedLink = nil
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .iBeam)
            let whole = NSRange(location: 0, length: storage.length)
            storage.enumerateAttribute(ReadingText.link, in: whole) { value, range, _ in
                guard value != nil else { return }
                let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                layoutManager.enumerateEnclosingRects(
                    forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                    in: container
                ) { rect, _ in self.addCursorRect(rect, cursor: .pointingHand) }
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            menu.addItem(withTitle: "Copier", action: #selector(copy(_:)), keyEquivalent: "")
            return menu
        }

        // MARK: Keys

        override func resignFirstResponder() -> Bool {
            // As in a page, the selection goes when the focus leaves its texts: into the composer,
            // say. The focus is known once it moved.
            DispatchQueue.main.async { [weak self] in
                guard let self, let group, !(window?.firstResponder is SelectableTextView) else { return }
                group.select(nil)
            }
            return super.resignFirstResponder()
        }

        override func keyDown(with event: NSEvent) {
            // The group decides alone, so the key never reaches a second handler above that would
            // count it as a second press.
            if event.keyCode == Self.escapeKey, let onEscape = group?.onEscape {
                onEscape()
                return
            }
            super.keyDown(with: event)
        }

        private static let escapeKey: UInt16 = 53

        @objc func copy(_ sender: Any?) {
            guard let text = group?.copiedText, !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        override func selectAll(_ sender: Any?) {
            guard let first = path.first else { return }
            group?.selectAll(under: [first])
        }

    }

    extension SelectableTextView: NSMenuItemValidation {
        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            if menuItem.action == #selector(copy(_:)) { return group?.selection?.isEmpty == false }
            return menuItem.action == #selector(selectAll(_:))
        }
    }
#endif
