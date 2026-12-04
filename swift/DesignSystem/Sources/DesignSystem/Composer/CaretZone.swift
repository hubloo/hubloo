import SwiftUI

/// ComposerTextLink is the text of the composer a bubble holds, which the margin around it reaches:
/// the text registers itself as it shows.
@MainActor
final class ComposerTextLink {
    #if canImport(AppKit)
        /// The text, while it shows.
        weak var view: InputScrollView?
    #endif
}

extension EnvironmentValues {
    /// composerTextLink is the link of the bubble the text of a composer stands in, nil outside one.
    @Entry var composerTextLink: ComposerTextLink?
}

#if canImport(AppKit)
    import AppKit

    /// CaretZone lies behind the content of a bubble of the composer and takes the presses that land
    /// on none of its controls, beside, above or below the text, as presses in the text: the caret
    /// goes to the nearest place of the lines it shows, a drag from there selects, a double click a
    /// word. The pointer shows the I-beam over it. A bubble without an editable text, as a dock,
    /// leaves every press through.
    struct CaretZone: NSViewRepresentable {
        let link: ComposerTextLink

        func makeNSView(context: Context) -> CaretZoneView {
            let view = CaretZoneView()
            view.link = link
            return view
        }

        func updateNSView(_ view: CaretZoneView, context: Context) {
            view.link = link
        }
    }

    /// CaretZoneView hands its presses to the text of the composer of its bubble.
    final class CaretZoneView: NSView {
        var link: ComposerTextLink?
        /// What sets the cursor; a test answers for it.
        var setCursor: (NSCursor) -> Void = { $0.set() }
        /// Whether the pointer last stood on the margin or the text, which show the I-beam.
        private var showsIBeam = false
        private var tracking: NSTrackingArea?

        /// The text the presses go to: shown in the same window, and taking edits.
        var text: InputTextView? {
            guard let textView = link?.view?.textView, let window, textView.window === window, textView.isEditable,
                !textView.isHiddenOrHasHiddenAncestor
            else { return nil }
            return textView
        }

        /// The zone takes the presses within the rounded shape of the bubble alone, its corners out.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard text != nil else { return nil }
            let local = convert(point, from: superview)
            guard NSBezierPath(roundedRect: bounds, xRadius: Radius.pill, yRadius: Radius.pill).contains(local) else {
                return nil
            }
            return super.hitTest(point)
        }

        /// A press in the bubble of a window in the background puts the caret there too, as it
        /// brings the window forward.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// A press puts the caret where it lands in the text, a double click selects a word there, a
        /// triple click its paragraph, a press with Shift extends the selection, and the press is
        /// followed until it lifts, selecting to where the pointer lands. Every point lands on the
        /// lines the text shows, so a drag along the margin never reaches a line scrolled away.
        override func mouseDown(with event: NSEvent) {
            guard let text, let window else { return super.mouseDown(with: event) }
            window.makeFirstResponder(text)
            let granularity: NSSelectionGranularity =
                switch event.clickCount {
                case ...1: .selectByCharacter
                case 2: .selectByWord
                default: .selectByParagraph
                }
            let pressed = Self.index(of: event, in: text)
            var anchor = pressed
            if event.modifierFlags.contains(.shift) {
                // The far end of the selection stays, as in any text.
                let selected = text.selectedRange()
                anchor = pressed < selected.location ? NSMaxRange(selected) : selected.location
            }
            Self.select(from: anchor, to: pressed, by: granularity, in: text, isDone: false)
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                let isDone = next.type == .leftMouseUp
                Self.select(from: anchor, to: Self.index(of: next, in: text), by: granularity, in: text, isDone: isDone)
                if isDone { return }
            }
        }

        /// The place of the text an event of the press lands on.
        static func index(of event: NSEvent, in text: NSTextView) -> Int {
            let point = text.convert(event.locationInWindow, from: nil)
            return text.characterIndexForInsertion(at: landing(of: point, in: text.visibleRect))
        }

        /// Selects the text between two places, widened to the words or paragraphs they touch.
        static func select(
            from anchor: Int, to focus: Int, by granularity: NSSelectionGranularity, in text: NSTextView, isDone: Bool
        ) {
            let proposed = NSRange(location: min(anchor, focus), length: abs(focus - anchor))
            let range =
                granularity == .selectByCharacter
                ? proposed : text.selectionRange(forProposedRange: proposed, granularity: granularity)
            text.setSelectedRange(range, affinity: .downstream, stillSelecting: !isDone)
        }

        /// The point of the lines shown, visible in the coordinates of the text, nearest to point: a
        /// press beside them lands at the start or the end of a line, above them on the first line
        /// shown, below them on the last.
        static func landing(of point: CGPoint, in visible: CGRect) -> CGPoint {
            // The first and the last points of the view lie on its first and last lines: its top edge
            // reads as above the text, its start, and its bottom edge as the line below.
            let top = visible.minY + 1
            let bottom = max(top, visible.maxY - 1)
            return CGPoint(x: min(max(point.x, visible.minX), visible.maxX), y: min(max(point.y, top), bottom))
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard tracking == nil else { return }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
                owner: self)
            addTrackingArea(area)
            tracking = area
        }

        override func cursorUpdate(with event: NSEvent) {
            pointerMoved(event)
        }

        override func mouseMoved(with event: NSEvent) {
            pointerMoved(event)
        }

        /// Out of the bubble, the I-beam the zone showed gives way to the arrow, until the views the
        /// pointer reaches set theirs.
        override func mouseExited(with event: NSEvent) {
            if showsIBeam { setCursor(.arrow) }
            showsIBeam = false
        }

        /// Shows the I-beam over the margin at each move, the text it borders setting its own as the
        /// pointer leaves it, and the arrow once as the pointer moves from the text or the margin
        /// onto a control, which keeps its own as the pointer moves over it. A bubble without an
        /// editable text leaves the cursor be.
        private func pointerMoved(_ event: NSEvent) {
            guard text != nil else { return }
            let view = viewUnderPointer(event)
            if view === self {
                showsIBeam = true
                setCursor(.iBeam)
            } else if view?.showsTextCursor == true {
                showsIBeam = true
            } else if showsIBeam {
                showsIBeam = false
                setCursor(.arrow)
            }
        }

        /// The view the window finds under the pointer, a control over the zone included.
        private func viewUnderPointer(_ event: NSEvent) -> NSView? {
            guard let content = window?.contentView else { return nil }
            let point =
                content.superview.map { $0.convert(event.locationInWindow, from: nil) } ?? event.locationInWindow
            return content.hitTest(point)
        }
    }

    extension NSView {
        /// Whether the view shows the I-beam of a text under the pointer, which the views a composer
        /// floats over leave be: a text, or the margin of the text of a composer.
        public var showsTextCursor: Bool {
            self is NSTextView || self is CaretZoneView
        }
    }
#endif
