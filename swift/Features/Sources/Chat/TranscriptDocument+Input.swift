import AppKit
import DesignSystem

extension TranscriptDocument: FocusKeeping {
    override var acceptsFirstResponder: Bool { true }

    /// The conversation keeps the focus as its window takes the keys again while it holds a
    /// selection, which ⌘C copies; the composer takes it back otherwise.
    var keepsFocus: Bool { selector?.hasSelection ?? false }

    /// A press out of the actions of a row selects text: a drag selects to where the pointer is,
    /// scrolling the conversation when it nears an edge, a double click a word, a triple click a
    /// whole text, a press with Shift extends the selection. The press is followed until it lifts,
    /// as a text view does.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let selector else { return }
        let start = convert(event.locationInWindow, from: nil)
        selector.beginSelection(
            at: start, clickCount: event.clickCount, extending: event.modifierFlags.contains(.shift))
        guard let window else { return }
        NSEvent.startPeriodicEvents(afterDelay: Self.autoscrollDelay, withPeriod: Self.autoscrollPeriod)
        defer { NSEvent.stopPeriodicEvents() }
        var last = event
        var moved = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            if next.type == .leftMouseUp {
                selector.endSelection(
                    at: convert(next.locationInWindow, from: nil), clickCount: event.clickCount, moved: moved)
                return
            }
            if next.type == .leftMouseDragged { last = next }
            autoscroll(with: last)
            let point = convert(last.locationInWindow, from: nil)
            moved = moved || hypot(point.x - start.x, point.y - start.y) > Self.dragThreshold
            if moved { selector.extendSelection(to: point) }
        }
    }

    /// When the pointer held past an edge scrolls the conversation again, and how often.
    static let autoscrollDelay: TimeInterval = 0.1
    static let autoscrollPeriod: TimeInterval = 0.05
    /// How far the pointer goes before a press is a drag.
    static let dragThreshold: CGFloat = 3

    @objc func copy(_ sender: Any?) {
        selector?.copySelection()
    }

    override func selectAll(_ sender: Any?) {
        selector?.selectAllText()
    }

    @objc func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return selector?.hasSelection ?? false }
        return true
    }

    /// "Copy" on the text selected, under a secondary click.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard selector?.hasSelection == true else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(
            title: String(localized: "Copy", bundle: #bundle), action: #selector(copy(_:)), keyEquivalent: "c")
        item.target = self
        menu.addItem(item)
        return menu
    }

    /// The keys that scroll a conversation once it has the focus, and Escape, which lets go of the
    /// selection when there is one, or else stops the agent or goes on to the views around it.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == Self.escapeKey {
            if selector?.clearSelection() == true { return }
            if onEscape?() != true { super.keyDown(with: event) }
            return
        }
        interpretKeyEvents([event])
    }

    override func scrollPageDown(_ sender: Any?) { scrollBy(page: 1) }
    override func scrollPageUp(_ sender: Any?) { scrollBy(page: -1) }
    override func pageDown(_ sender: Any?) { scrollBy(page: 1) }
    override func pageUp(_ sender: Any?) { scrollBy(page: -1) }
    override func moveDown(_ sender: Any?) { scrollBy(points: Self.lineStep) }
    override func moveUp(_ sender: Any?) { scrollBy(points: -Self.lineStep) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { scrollTo(offset: -.greatestFiniteMagnitude) }
    override func scrollToEndOfDocument(_ sender: Any?) { scrollTo(offset: .greatestFiniteMagnitude) }
    override func moveToBeginningOfDocument(_ sender: Any?) { scrollTo(offset: -.greatestFiniteMagnitude) }
    override func moveToEndOfDocument(_ sender: Any?) { scrollTo(offset: .greatestFiniteMagnitude) }

    /// The key code of Escape.
    static let escapeKey: UInt16 = 53
    /// How far an arrow key scrolls.
    static var lineStep: CGFloat { Spacing.xl * 2 }

    private func scrollBy(page: CGFloat) {
        guard let clip = enclosingScrollView?.contentView else { return }
        scrollBy(points: page * max(clip.bounds.height - Spacing.xl * 2, Spacing.xl))
    }

    private func scrollBy(points: CGFloat) {
        guard let clip = enclosingScrollView?.contentView else { return }
        scrollTo(offset: clip.bounds.minY + points)
    }

    /// Scrolls to a height, within the ends of the conversation.
    func scrollTo(offset: CGFloat) {
        guard let scrollView = enclosingScrollView else { return }
        let clip = scrollView.contentView
        let top = -scrollView.contentInsets.top
        let bottom = max(frame.height + scrollView.contentInsets.bottom - clip.bounds.height, top)
        let before = clip.bounds.minY
        clip.scroll(to: CGPoint(x: 0, y: min(max(offset, top), bottom)))
        scrollView.reflectScrolledClipView(clip)
        onReaderScroll?(clip.bounds.minY - before)
    }
}
