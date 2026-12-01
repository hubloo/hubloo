import AppKit
import DesignSystem
import SwiftUI
import Testing

@testable import Sidebar

@MainActor @Suite struct SidebarPagerTests {
    @Test func theFirstViewShowsInPlace() {
        let pager = SidebarPager()
        pager.show(.recents)
        #expect(pager.shown == .recents)
        #expect(pager.slide == .forward)
    }

    @Test func eachSwitchSlidesByThePlacesOfTheViewsItLeavesAndReaches() {
        let pager = SidebarPager()
        pager.show(.inProgress)
        let switches: [(SidebarMode, SidebarSlide)] = [
            (.projects, .forward), (.inProgress, .backward), (.projects, .forward), (.recents, .forward),
            (.search, .forward), (.projects, .backward), (.inProgress, .backward), (.search, .forward),
        ]
        for (mode, slide) in switches {
            pager.show(mode)
            #expect(pager.shown == mode)
            #expect(pager.slide == slide, "to \(mode)")
        }
    }

    @Test func showingTheViewOnScreenKeepsTheLastSlide() {
        let pager = SidebarPager()
        pager.show(.recents)
        pager.show(.projects)
        pager.show(.projects)
        #expect(pager.slide == .backward)
    }

    @Test func theViewLeavingAndTheViewComingMoveTheSameWay() {
        // A switch to a later view: the new one comes from the trailing edge, the old one leaves by
        // the leading edge, both moving toward the leading edge.
        #expect(SidebarPageTransition.offset(of: .willAppear, slide: .forward) == 1)
        #expect(SidebarPageTransition.offset(of: .didDisappear, slide: .forward) == -1)
        #expect(SidebarPageTransition.offset(of: .willAppear, slide: .backward) == -1)
        #expect(SidebarPageTransition.offset(of: .didDisappear, slide: .backward) == 1)
        #expect(SidebarPageTransition.offset(of: .identity, slide: .backward) == 0)
    }

    @Test func theViewLeavingReadsTheSlideOfTheSwitchItLeavesBy() {
        // The transition a view was drawn with outlives the switch: it reads the slide of the
        // pager as the view goes, so a view drawn on a forward switch leaves backward when the next
        // switch goes back.
        let pager = SidebarPager()
        pager.show(.inProgress)
        pager.show(.projects)
        let drawn = pager.transition
        pager.show(.inProgress)
        #expect(SidebarPageTransition.offset(of: .didDisappear, slide: drawn.pager.slide) == 1)
    }
}

/// SidebarPagesTests switch the views of the sidebar in the very container the sidebar draws them
/// in, hosted off screen, and look at a frame drawn halfway through the slide: the view that comes
/// in must come from the side of its place in the switcher, whatever the switch before it.
@MainActor @Suite struct SidebarPagesTests {
    @Test func theViewComingInComesFromTheSideOfItsPlaceInTheSwitcher() throws {
        let host = try PagesHost()
        host.show(.inProgress, settle: true)
        // In progress, then Projects to its right: Projects comes in from the trailing edge.
        host.show(.projects)
        #expect(try host.paintedSide(of: .projects) == .trailing)
        host.settle()
        // Back to In progress, to its left: it comes in from the leading edge.
        host.show(.inProgress)
        #expect(try host.paintedSide(of: .inProgress) == .leading)
        host.settle()
        // And again forward, then forward once more past it, then back over two places.
        host.show(.projects)
        #expect(try host.paintedSide(of: .projects) == .trailing)
        host.settle()
        host.show(.recents)
        #expect(try host.paintedSide(of: .recents) == .trailing)
        host.settle()
        host.show(.inProgress)
        #expect(try host.paintedSide(of: .inProgress) == .leading)
    }
}

/// PagesHost draws SidebarPages in a borderless window laid off every screen, never ordered front:
/// each view is a plain page, the one looked for painted, the others clear.
@MainActor private final class PagesHost {
    private let size = CGSize(width: 200, height: 60)
    private let model = PagesModel()
    private let host: NSHostingView<PagesProbe>
    private let window: NSWindow

    init() throws {
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: PagesProbe(model: model))
        window.contentView = host
    }

    /// show switches to mode as the switcher does; settle lets the slide end first.
    func show(_ mode: SidebarMode, settle: Bool = false) {
        model.painted = mode
        model.mode = mode
        run(for: .milliseconds(90))
        if settle { self.settle() }
    }

    /// settle lets the slide under way end.
    func settle() {
        run(for: .milliseconds(900))
    }

    /// paintedSide is the half of the sidebar the page of mode covers most, halfway through its slide.
    func paintedSide(of mode: SidebarMode) throws -> Edge? {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        func painted(_ column: CGFloat) -> Bool {
            (bitmap.colorAt(x: Int(column * scale), y: Int(size.height / 2 * scale))?.alphaComponent ?? 0) > 0.05
        }
        let columns = stride(from: CGFloat(2), to: size.width - 2, by: 2)
        let leading = columns.filter { $0 < size.width / 2 && painted($0) }.count
        let trailing = columns.filter { $0 > size.width / 2 && painted($0) }.count
        if leading == trailing { return nil }
        return leading > trailing ? .leading : .trailing
    }

    private func run(for duration: Duration) {
        let end = Date.now.addingTimeInterval(Double(duration.components.attoseconds) / 1e18)
        while Date.now < end {
            host.layoutSubtreeIfNeeded()
            host.display()
            RunLoop.main.run(until: .now.addingTimeInterval(0.005))
        }
    }
}

@MainActor @Observable private final class PagesModel {
    var mode = SidebarMode.inProgress
    var painted = SidebarMode.inProgress
}

private struct PagesProbe: View {
    let model: PagesModel
    @State private var pager = SidebarPager()

    var body: some View {
        SidebarPages(mode: model.mode, pager: pager, animation: Motion.standard) { mode in
            Rectangle().fill(mode == model.painted ? Theme.standard.textPrimary : .clear)
        }
    }
}
