import AppKit
import DesignSystem

extension TranscriptDocument: FocusKeeping {
    /// The window gives the focus to the view a press lands on when that view accepts it, before
    /// the view has the press: the conversation refuses, so a press that selects nothing leaves the
    /// focus in the composer. It takes the focus itself once a press selects text (mouseDown).
    override var acceptsFirstResponder: Bool { false }

    /// Tab still reaches the conversation, whose keys then scroll it.
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }

    /// The conversation keeps the focus as its window takes the keys again while it holds a
    /// selection, which ⌘C copies, or a card holds its keys; the composer takes it back otherwise.
    var keepsFocus: Bool { (selector?.hasSelection ?? false) || (holdsCardKeys?() ?? false) }

    /// The conversation lets go of the focus, as the composer takes it: no card holds the keys.
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onResign?() }
        return resigned
    }

    /// A press out of the actions of a row gives the keys to the card under it, or to none, and
    /// selects text: a drag selects to where the pointer is, scrolling the conversation when it nears
    /// an edge, a double click a word, a triple click a whole text, a press with Shift extends the
    /// selection. The press is followed until it lifts, as a text view does. Once it lifts, the
    /// conversation holds the focus if the press left text selected, which ⌘C copies, or gave a card
    /// the keys, and gives it up otherwise, for the chat to hand it back to its composer.
    override func mouseDown(with event: NSEvent) {
        defer { focusFollowsSelection() }
        let start = convert(event.locationInWindow, from: nil)
        onPress?(start)
        guard let selector else { return }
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

    /// Takes the focus while text is selected or a card holds the keys, and gives it up, to the
    /// window, once neither is.
    private func focusFollowsSelection() {
        guard let window else { return }
        let holds = window.firstResponder === self
        if keepsFocus {
            if !holds { window.makeFirstResponder(self) }
        } else if holds {
            window.makeFirstResponder(nil)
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

    /// The keys that scroll a conversation once it has the focus, a digit and Return, which go to the
    /// card clicked last while one holds the keys, and Escape, which lets go of the selection when
    /// there is one, or else stops the agent or goes on to the views around it.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == Self.escapeKey {
            if selector?.clearSelection() == true { return }
            if onEscape?() != true { super.keyDown(with: event) }
            return
        }
        if let key = Self.cardKey(of: event), onCardKey?(key) == true { return }
        interpretKeyEvents([event])
    }

    /// The command a key sends to a card (`CardKey`): a digit or Return pressed without ⌘, ⌃ or ⌥;
    /// nil for any other.
    static func cardKey(of event: NSEvent) -> String? {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return nil }
        if event.keyCode == returnKey || event.keyCode == enterKey { return CardKey.return }
        guard let typed = event.charactersIgnoringModifiers, typed.count == 1, let digit = Int(typed) else {
            return nil
        }
        return CardKey.digit(digit)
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

    /// The key codes of Escape, Return and the Enter of the keypad.
    static let escapeKey: UInt16 = 53
    static let returnKey: UInt16 = 36
    static let enterKey: UInt16 = 76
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
