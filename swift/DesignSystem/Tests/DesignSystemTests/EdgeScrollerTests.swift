#if canImport(AppKit)
    import AppKit
    import SwiftUI
    import Testing

    @testable import DesignSystem

    /// How the pages a drag hovers scroll as it nears an edge of what they show.
    @MainActor @Suite struct EdgeScrollerTests {
        /// A page 200 points wide and high showing a board of the given size.
        @MainActor
        final class Page {
            let scroller = EdgeScroller()
            let scrollView = NSScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
            private let window: NSWindow
            /// Where the scroller last said the drag is, on the board.
            var location: CGPoint?

            init(width: CGFloat = 200, height: CGFloat = 1000) {
                window = NSWindow(
                    contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 200), styleMask: [.borderless],
                    backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let board = EdgeScrollAnchor(frame: CGRect(x: 0, y: 0, width: width, height: height))
                scrollView.documentView = board
                window.contentView = scrollView
                scroller.anchor = board
            }

            var offset: CGPoint { scrollView.contentView.bounds.origin }

            /// Lets the page scroll as long as it does for the drag.
            func settle() {
                while scroller.scroll(for: 0.02) {}
            }

            /// Hovers a point of what the page shows, from its top left corner.
            func hover(_ point: CGPoint) {
                scroller.follow(CGPoint(x: offset.x + point.x, y: offset.y + point.y)) { [unowned self] in location = $0
                }
            }
        }

        @Test func aDragNearTheBottomScrollsDownToTheEnd() {
            let page = Page()
            page.hover(CGPoint(x: 100, y: 195))
            page.settle()
            #expect(page.offset.y == 800)
            #expect(page.location == CGPoint(x: 100, y: 995), "under the pointer, which did not move")
            #expect(page.offset.x == 0)
        }

        @Test func aDragNearTheTopScrollsUpToTheStart() {
            let page = Page()
            page.scrollView.contentView.scroll(to: CGPoint(x: 0, y: 300))
            page.hover(CGPoint(x: 100, y: 5))
            page.settle()
            #expect(page.offset.y == 0)
            #expect(page.location == CGPoint(x: 100, y: 5))
        }

        @Test func aDragNearASideScrollsAWideBoard() {
            let page = Page(width: 500, height: 200)
            page.hover(CGPoint(x: 195, y: 100))
            page.settle()
            #expect(page.offset.x == 300)
            #expect(page.offset.y == 0)
        }

        @Test func aDragAwayFromTheEdgesScrollsNothing() {
            let page = Page()
            page.scrollView.contentView.scroll(to: CGPoint(x: 0, y: 300))
            page.hover(CGPoint(x: 100, y: 100))
            #expect(!page.scroller.scroll(for: 1))
            #expect(page.offset.y == 300)
        }

        @Test func aDragScrollsFasterAsItNearsTheEdge() {
            let (near, far) = (Page(), Page())
            near.hover(CGPoint(x: 100, y: 198))
            far.hover(CGPoint(x: 100, y: 200 - Size.dragScroll + 5))
            #expect(near.scroller.scroll(for: 0.1))
            #expect(far.scroller.scroll(for: 0.1))
            #expect(near.offset.y > far.offset.y)
            #expect(far.offset.y > 0)
        }

        @Test func aDragThatLeavesStopsTheScroll() {
            let page = Page()
            page.hover(CGPoint(x: 100, y: 195))
            page.scroller.stop()
            #expect(!page.scroller.scroll(for: 1))
            #expect(page.offset.y == 0)
        }
    }
#endif
