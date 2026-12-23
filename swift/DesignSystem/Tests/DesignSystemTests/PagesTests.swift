import SwiftUI
import Testing

@testable import DesignSystem

@MainActor @Suite struct PagerTests {
    /// Pages in the order of their numbers.
    private func slide(_ old: Int, _ new: Int) -> PageSlide { new < old ? .backward : .forward }

    @Test func theFirstPageShowsInPlace() {
        let pager = Pager<Int>()
        pager.show(2, slide: slide)
        #expect(pager.shown == 2)
        #expect(pager.slide == nil)
    }

    @Test func eachChangeSlidesFromThePageItLeaves() {
        let pager = Pager<Int>()
        pager.show(0, slide: slide)
        for (page, slide) in [(1, PageSlide.forward), (0, .backward), (1, .forward), (3, .forward), (2, .backward)] {
            pager.show(page, slide: self.slide)
            #expect(pager.shown == page)
            #expect(pager.slide == slide, "to \(page)")
        }
    }

    @Test func showingThePageOnScreenKeepsTheLastSlide() {
        let pager = Pager<Int>()
        pager.show(2, slide: slide)
        pager.show(1, slide: slide)
        pager.show(1, slide: slide)
        #expect(pager.slide == .backward)
    }

    @Test func thePageLeavingAndThePageComingMoveTheSameWay() {
        // Going on: the new page comes from the trailing edge, the old one leaves by the leading edge, both
        // moving toward the leading edge.
        typealias Slide = SlidingPageTransition<Int>
        #expect(Slide.offset(of: .willAppear, slide: .forward) == 1)
        #expect(Slide.offset(of: .didDisappear, slide: .forward) == -1)
        #expect(Slide.offset(of: .willAppear, slide: .backward) == -1)
        #expect(Slide.offset(of: .didDisappear, slide: .backward) == 1)
        #expect(Slide.offset(of: .identity, slide: .backward) == 0)
    }

    @Test func thePageLeavingReadsTheSlideOfTheChangeItLeavesBy() throws {
        // The transition a page was drawn with outlives the change: it reads the slide of the pager as the
        // page goes, so a page drawn going on leaves going back when the next change goes back.
        let pager = Pager<Int>()
        pager.show(0, slide: slide)
        pager.show(1, slide: slide)
        let drawn = SlidingPageTransition(pager: pager)
        pager.show(0, slide: slide)
        #expect(SlidingPageTransition<Int>.offset(of: .didDisappear, slide: try #require(drawn.pager.slide)) == 1)
    }
}

@MainActor @Suite struct TrailTests {
    @Test func aPageKeepsTheWayItCameIn() {
        let trail = Trail<Int>()
        func arrival(_ page: Int) -> PageSlide? {
            trail.arrival(of: page) { old, new in new == 9 ? nil : new < old ? .backward : .forward }
        }
        #expect(arrival(1) == nil, "the first page shows at once")
        #expect(arrival(2) == .forward)
        #expect(arrival(2) == .forward, "drawn again")
        #expect(arrival(1) == .backward)
        #expect(arrival(9) == nil)
    }
}
