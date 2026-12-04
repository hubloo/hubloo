import AppKit
import DesignSystem

/// TranscriptPointer is what the conversation knows of the pointer over it: the row under it,
/// whether it is over the conversation, and when the rows under it last moved while it stood still.
@MainActor
final class TranscriptPointer {
    var tracking: NSTrackingArea?
    weak var hovered: RowCanvas?
    var isInside = false
    /// Whether the pointer was last over the composer floating over the conversation.
    var isUnderComposer = false
    /// Whether the composer shows its "/" or "@" list over the rows; the chat answers for it.
    var isListOpen: () -> Bool = { false }
    /// When the rows under a still pointer rest, and what tells the pointer then.
    var restsAt: Date?
    var timer: Timer?
    /// Whether the app is active, which alone sets the cursor; a test answers for it.
    var isAppActive: () -> Bool = { NSApp.isActive }
    /// Where the pointer is in a window; a test answers for it.
    var location: (NSWindow) -> CGPoint = { $0.mouseLocationOutsideOfEventStream }
    /// What sets the cursor the conversation itself sets, out of its rows; a test answers for it.
    var setCursor: (NSCursor) -> Void = { $0.set() }
    /// The view of a window under a point of the window, as AppKit finds it; a test answers for it.
    var hitTest: (NSWindow, CGPoint) -> NSView? = { window, point in
        window.contentView.flatMap { $0.hitTest($0.superview?.convert(point, from: nil) ?? point) }
    }

    /// How long the rows under a still pointer rest before it says what they would click.
    static let rest: TimeInterval = 0.1
}

extension TranscriptDocument {
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointer.tracking == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        pointer.tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        pointer.isInside = true
    }

    override func mouseMoved(with event: NSEvent) {
        pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    /// AppKit asks the cursor as the pointer comes in: the row under it says it, rather than the
    /// arrow AppKit would set.
    override func cursorUpdate(with event: NSEvent) {
        pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        pointer.isInside = false
        pointer.isUnderComposer = false
        pointer.hovered?.pointerLeft()
        pointer.hovered = nil
        pointer.setCursor(.arrow)
    }

    /// The row under the pointer shows what it would click and sets the cursor, once a move of the
    /// pointer, the end of a scroll or the rows coming to rest changed what lies under it; never on
    /// every frame, and only while the app is active, as AppKit tells the pointer's moves.
    func refreshPointer() {
        // Told now, the pointer has no rows to wait for.
        pointer.restsAt = nil
        guard pointer.isAppActive(), let window, let clip = enclosingScrollView?.contentView else { return }
        let point = convert(pointer.location(window), from: nil)
        guard clip.bounds.contains(point) else { return }
        pointerMoved(to: point)
    }

    /// The rows under a still pointer moved or changed, as the agent writes, a row comes above or the
    /// view moves for the conversation: the pointer says what lies under it once they rest, a
    /// moment after the last change.
    func rowsMovedUnderPointer() {
        guard pointer.isInside else { return }
        pointer.restsAt = Date(timeIntervalSinceNow: TranscriptPointer.rest)
        if pointer.timer == nil { waitForRowsToRest() }
    }

    private func waitForRowsToRest() {
        guard let restsAt = pointer.restsAt else { return }
        pointer.timer = Timer.scheduledTimer(
            withTimeInterval: max(restsAt.timeIntervalSinceNow, 0), repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rowsMayRest() }
        }
    }

    private func rowsMayRest() {
        pointer.timer = nil
        guard let restsAt = pointer.restsAt else { return }
        // Rows that moved again meanwhile rest later.
        guard restsAt.timeIntervalSinceNow <= 0 else { return waitForRowsToRest() }
        pointer.restsAt = nil
        refreshPointer()
    }

    private func pointerMoved(to point: CGPoint) {
        pointer.isInside = true
        let isUnderComposer = isUnderComposer(point)
        defer { pointer.isUnderComposer = isUnderComposer }
        let canvas = isUnderComposer ? nil : index(at: max(point.y, 0)).flatMap { self.canvas(at: $0) }
        if pointer.hovered !== canvas { pointer.hovered?.pointerLeft() }
        pointer.hovered = canvas
        if isUnderComposer {
            // The composer floats over the bottom of the conversation: crossing into it leaves the
            // arrow, once, rather than the cursor of a row, or the I-beam where the pointer lands on
            // its text or the margin of its bubble, which set the same whichever AppKit tells last.
            if !pointer.isUnderComposer {
                pointer.setCursor(hitView(at: point)?.showsTextCursor == true ? .iBeam : .arrow)
            }
        } else if let canvas {
            canvas.pointerMoved(to: canvas.convert(point, from: self))
        } else {
            pointer.setCursor(.arrow)
        }
    }

    /// The view the window finds at a point of the document, the composer floating over it too.
    private func hitView(at point: CGPoint) -> NSView? {
        guard let window else { return nil }
        return pointer.hitTest(window, convert(point, to: nil))
    }

    /// Whether a point of the document lies under the composer that floats over the conversation,
    /// or under the "/" or "@" list it opens above itself.
    private func isUnderComposer(_ point: CGPoint) -> Bool {
        guard let scrollView = enclosingScrollView else { return false }
        if point.y > scrollView.contentView.bounds.maxY - scrollView.contentInsets.bottom { return true }
        // The list takes none of the room of the composer: the window alone tells where it stands,
        // asked only while it is open.
        guard pointer.isListOpen(), let hit = hitView(at: point) else { return false }
        return !hit.isDescendant(of: scrollView)
    }
}
