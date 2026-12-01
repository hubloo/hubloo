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
/// in, hosted off screen, and look at the frame the slide draws halfway: the view that comes in must
/// come from the side of its place in the switcher, whatever the switch before it. The slide is held
/// at its middle by an animation that never moves on, so the frame looked at does not depend on the
/// pace of the machine.
@MainActor @Suite struct SidebarPagesTests {
    /// A switch looked at halfway, after the switches before it.
    struct Case: Sendable, CustomTestStringConvertible {
        let before: [SidebarMode]
        let target: SidebarMode
        let side: Edge

        var testDescription: String { "\(before.map(\.rawValue)) → \(target.rawValue)" }
    }

    @Test(arguments: [
        // In progress, then Projects to its right: Projects comes in from the trailing edge.
        Case(before: [.inProgress], target: .projects, side: .trailing),
        // Back to In progress, to its left: it comes in from the leading edge, after a forward switch.
        Case(before: [.inProgress, .projects], target: .inProgress, side: .leading),
        // Forward again after going back.
        Case(before: [.inProgress, .projects, .inProgress], target: .projects, side: .trailing),
        // Forward past it, then back over two places.
        Case(before: [.inProgress, .projects], target: .recents, side: .trailing),
        Case(before: [.inProgress, .projects, .recents], target: .inProgress, side: .leading),
        Case(before: [.search], target: .inProgress, side: .leading),
    ])
    func theViewComingInComesFromTheSideOfItsPlaceInTheSwitcher(_ test: Case) throws {
        let host = PagesHost()
        for mode in test.before { host.show(mode, animation: nil) }
        host.show(test.target, animation: Animation(Halfway()))
        #expect(try host.paintedSide(of: test.target) == test.side)
    }
}

/// Halfway holds an animation at its middle, forever: the slide it drives stays where it is half done.
private struct Halfway: CustomAnimation {
    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        value.scaled(by: 0.5)
    }
}

/// PagesHost draws SidebarPages in a borderless window laid off every screen, never ordered front:
/// each view is a plain page, the one looked for painted, the others clear.
@MainActor private final class PagesHost {
    private let size = CGSize(width: 200, height: 60)
    private let model = PagesModel()
    private let host: NSHostingView<PagesProbe>
    private let window: NSWindow

    init() {
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: PagesProbe(model: model))
        window.contentView = host
        draw()
    }

    /// show switches to mode as the switcher does, with animation, or at once without one.
    func show(_ mode: SidebarMode, animation: Animation?) {
        model.animation = animation
        model.painted = mode
        model.mode = mode
        draw()
    }

    /// paintedSide is the half of the sidebar the page of mode covers most.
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

    /// draw lets the host update and draw a few frames; what it draws no longer depends on time.
    private func draw() {
        for _ in 0..<10 {
            host.layoutSubtreeIfNeeded()
            host.display()
            RunLoop.main.run(until: .now.addingTimeInterval(0.01))
        }
    }
}

@MainActor @Observable private final class PagesModel {
    var mode = SidebarMode.inProgress
    var painted = SidebarMode.inProgress
    var animation: Animation?
}

private struct PagesProbe: View {
    let model: PagesModel
    @State private var pager = SidebarPager()

    var body: some View {
        SidebarPages(mode: model.mode, pager: pager, animation: model.animation) { mode in
            Rectangle().fill(mode == model.painted ? Theme.standard.textPrimary : .clear)
        }
    }
}
