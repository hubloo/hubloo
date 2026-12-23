import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// EdgeScroller scrolls the pages a view stands in while a drag over it nears an edge of what they
/// show, the faster the nearer: AppKit scrolls for a drag over a table alone. It goes on under a
/// pointer that rests there, until the end of the page or stop. On iOS, the system does it.
@MainActor
public final class EdgeScroller {
    #if os(macOS)
        /// The points a second a page scrolls with the drag right at its edge.
        private static let speed: CGFloat = 900
        /// The time between two steps, a frame, and the longest one counts for, so that a busy main
        /// thread never makes the page jump.
        private static let frame = Duration.milliseconds(16)
        private static let longestStep: TimeInterval = 0.1

        /// The view the drag hovers, whose coordinates the drag is told in.
        weak var anchor: NSView?
        /// Where the drag is, in the window.
        private var pointer: CGPoint?
        private var moved: (CGPoint) -> Void = { _ in }
        private var scrolling: Task<Void, Never>?
    #endif

    public init() {}

    /// follow scrolls for a drag at location, in the view; moved hears where the drag is in it after
    /// each step, the view having moved under it.
    public func follow(_ location: CGPoint, moved: @escaping (CGPoint) -> Void) {
        #if os(macOS)
            pointer = anchor?.convert(location, to: nil)
            self.moved = moved
            guard scrolling == nil else { return }
            scrolling = Task { [weak self] in
                var last = ContinuousClock.now
                while (try? await Task.sleep(for: Self.frame)) != nil {
                    let now = ContinuousClock.now
                    guard let self, self.scroll(for: (now - last) / .seconds(1)) else { break }
                    last = now
                }
                if !Task.isCancelled { self?.scrolling = nil }
            }
        #endif
    }

    /// stop ends the scroll, as the drag leaves or drops.
    public func stop() {
        #if os(macOS)
            scrolling?.cancel()
            (scrolling, pointer, moved) = (nil, nil, { _ in })
        #endif
    }

    #if os(macOS)
        /// scroll takes one step of the time given, and says whether a page moved.
        func scroll(for time: TimeInterval) -> Bool {
            guard let pointer, let anchor else { return false }
            var hasMoved = false
            var page = anchor.enclosingScrollView
            while let scrollView = page {
                if Self.scroll(scrollView, for: min(time, Self.longestStep), toward: pointer) { hasMoved = true }
                page = scrollView.enclosingScrollView
            }
            if hasMoved { moved(anchor.convert(pointer, from: nil)) }
            return hasMoved
        }

        private static func scroll(_ page: NSScrollView, for time: TimeInterval, toward pointer: CGPoint) -> Bool {
            let clip = page.contentView
            let (shown, point) = (clip.bounds, clip.convert(pointer, from: nil))
            var next = shown
            next.origin.x += step(from: point.x, in: shown.minX...shown.maxX, for: time)
            next.origin.y += step(from: point.y, in: shown.minY...shown.maxY, for: time)
            next = clip.constrainBoundsRect(next)
            guard next.origin != shown.origin else { return false }
            clip.scroll(to: next.origin)
            page.reflectScrolledClipView(clip)
            return true
        }

        /// How far a page moves on one axis, on which it shows shown, for a drag at position.
        private static func step(
            from position: CGFloat, in shown: ClosedRange<CGFloat>, for time: TimeInterval
        ) -> CGFloat {
            guard shown.contains(position) else { return 0 }
            let reach = min(Size.dragScroll, (shown.upperBound - shown.lowerBound) / 3)
            let (before, after) = (position - shown.lowerBound, shown.upperBound - position)
            guard min(before, after) < reach else { return 0 }
            // A whole point at least, which a page never rounds away.
            let distance = max(1, (speed * time * (1 - min(before, after) / reach)).rounded())
            return before < after ? -distance : distance
        }
    #endif
}

extension View {
    /// scrolled lets scroller scroll the pages the view stands in, for a drag told in its coordinates.
    @ViewBuilder
    public func scrolled(by scroller: EdgeScroller) -> some View {
        #if os(macOS)
            background { EdgeScrollAnchorView(scroller: scroller) }
        #else
            self
        #endif
    }
}

#if os(macOS)
    /// EdgeScrollAnchorView lays the anchor of a scroller under a view.
    private struct EdgeScrollAnchorView: NSViewRepresentable {
        let scroller: EdgeScroller

        func makeNSView(context: Context) -> EdgeScrollAnchor { EdgeScrollAnchor() }

        func updateNSView(_ view: EdgeScrollAnchor, context: Context) { scroller.anchor = view }
    }

    /// EdgeScrollAnchor is a view of AppKit with the coordinates of SwiftUI, from its top left corner,
    /// which lets the clicks through.
    final class EdgeScrollAnchor: NSView {
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
#endif
