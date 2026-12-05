import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// TableListDrag is what a row dragged carries out of its list: a value under a type of the
/// pasteboard, which the views that take that type read.
public struct TableListDrag: Equatable, Sendable {
    /// type is the type of the pasteboard the value goes under.
    public let type: String
    /// value is what the row carries.
    public let value: String

    /// TableListDrag carries value under type.
    public init(type: String, value: String) {
        self.type = type
        self.value = value
    }
}

#if os(macOS)
    /// TableListCell hosts the row of a cell. It sizes nothing itself, the table giving it its
    /// frame, and starts a drag once the pointer pressed on it moves far enough. Its size follows its
    /// row at once, while its origin may slide, as a swipe moves it. A press on a row of a window in
    /// the background lands on the row as it brings the window forward.
    final class TableListCell<Content: View>: NSHostingView<Content> {
        /// The distance the pointer moves before a press becomes a drag.
        static var dragThreshold: CGFloat { 4 }

        weak var coordinator: AnyObject?
        private var pressedAt: NSPoint?

        required init(rootView: Content) {
            super.init(rootView: rootView)
            sizingOptions = []
            safeAreaRegions = []
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("TableListCell is made in code")
        }

        override func animation(forKey key: NSAnimatablePropertyKey) -> Any? {
            // A row whose height animates resizes its cell within the animation: AppKit would then
            // animate the size of a hosting view step by step on the main thread, and steps that stop
            // coming leave the cell at its old height in the taller row, the block of the row centred
            // in it, off its row.
            key == "frameSize" ? nil : super.animation(forKey: key)
        }

        // The user coming back from another app opens the session they click at once, rather than
        // the session left open.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            pressedAt = event.locationInWindow
            super.mouseDown(with: event)
        }

        override func mouseDragged(with event: NSEvent) {
            if let start = pressedAt,
                hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
                    >= Self.dragThreshold
            {
                pressedAt = nil
                if (coordinator as? DragStarting)?.beginDrag(from: self, event: event) == true { return }
            }
            super.mouseDragged(with: event)
        }

        override func mouseUp(with event: NSEvent) {
            pressedAt = nil
            super.mouseUp(with: event)
        }
    }

    /// DragStarting starts the drag of a row from its cell.
    @MainActor
    protocol DragStarting: AnyObject {
        func beginDrag(from cell: NSView, event: NSEvent) -> Bool
    }
#endif
