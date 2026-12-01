#if os(macOS)
    import AppKit

    /// TableListRowView is the row view of a TableList. While its row is swiped, it moves its cell
    /// toward the leading edge by contentOffset and lays the strip of the actions in the room left at
    /// its trailing edge.
    ///
    /// It reads the scrolls of the trackpad over it before the list does, to hand a swipe to the
    /// swipe of the list. The override sits on the row and not on the table: a document view that
    /// reads the scrolls itself would make its scroll view scroll on the main thread.
    final class TableListRowView: NSTableRowView {
        /// How far the cell stands from its place, zero or less.
        var contentOffset: CGFloat = 0 {
            didSet { needsLayout = true }
        }
        /// The strip of the actions, behind the cell, while the row is swiped.
        var strip: NSView? {
            didSet {
                oldValue?.removeFromSuperview()
                if let strip { addSubview(strip, positioned: .below, relativeTo: nil) }
                needsLayout = true
            }
        }
        /// The width of the strip.
        var stripWidth: CGFloat = 0
        /// The swipe of the list the row belongs to.
        weak var swipe: TableListSwipe?

        override func layout() {
            super.layout()
            for subview in subviews where subview !== strip {
                subview.setFrameOrigin(NSPoint(x: contentOffset, y: subview.frame.minY))
            }
            strip?.frame = CGRect(x: bounds.width - stripWidth, y: 0, width: stripWidth, height: bounds.height)
        }

        override func scrollWheel(with event: NSEvent) {
            switch swipe?.route(event) ?? .list {
            case .swipe: return
            case .list: super.scrollWheel(with: event)
            case .listFrom(let began, let then):
                // The list may follow the gesture on its own from its beginning, reading the events
                // that come next: the one that told goes back first in line.
                if let then { NSApp.postEvent(then, atStart: true) }
                super.scrollWheel(with: began)
            }
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            swipe?.rowViewLeft(self)
            strip = nil
            contentOffset = 0
        }
    }
#endif
