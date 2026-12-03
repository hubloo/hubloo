import DesignSystem
import Observation
import SwiftUI

/// SidebarPager is the view of the sidebar on screen and the slide that brought it there. The
/// switcher sets the view of the navigation at once; the pager follows it, so the sidebar knows
/// which view it leaves and slides the right way.
@MainActor @Observable
public final class SidebarPager {
    /// shown is the view on screen, nil until the sidebar first shows one.
    public private(set) var shown: SidebarMode?
    /// slide is the way the last switch went. It is read by the transition of the views while they
    /// come and go, never drawn, so it is left out of the observation.
    @ObservationIgnored public private(set) var slide = SidebarSlide.forward

    public init() {}

    /// show puts mode on screen: the first view shows in place, a later one slides by its place in
    /// the switcher from the view it replaces.
    public func show(_ mode: SidebarMode) {
        guard let shown else {
            self.shown = mode
            return
        }
        guard shown != mode else { return }
        slide = SidebarSlide.between(shown, mode)
        self.shown = mode
    }

    /// transition moves the views of the sidebar along the slide of the switch under way.
    var transition: SidebarPageTransition {
        SidebarPageTransition(pager: self)
    }
}

/// SidebarPages shows the view of the sidebar the switcher chose, sliding from the one before it.
struct SidebarPages<Content: View>: View {
    let mode: SidebarMode
    let pager: SidebarPager
    /// animation is the movement of the slide, nil to switch at once.
    let animation: Animation?
    @ViewBuilder let content: (SidebarMode) -> Content

    var body: some View {
        ZStack(alignment: .top) {
            // Each view in a stack of its own: a view whose body is a condition with transitions of
            // its own, as the levels of the Folders view, would otherwise pass them up as the
            // transition of the whole view, in place of the slide of the pager.
            ZStack(alignment: .top) {
                content(pager.shown ?? mode)
            }
            .id(pager.shown ?? mode)
            .transition(pager.transition)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
        .onChange(of: mode, initial: true) { _, mode in
            withAnimation(animation) { pager.show(mode) }
        }
    }
}

/// SidebarPageTransition slides a view of the sidebar in or out along the slide of its pager. It
/// reads the slide as the view comes or goes, not when the view was last drawn: SwiftUI removes a
/// view with the transition it was last drawn with, which the switch has made stale.
struct SidebarPageTransition: Transition {
    let pager: SidebarPager

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .modifier(SidebarSlideEffect(widths: Self.offset(of: phase, slide: pager.slide)))
            .opacity(phase.isIdentity ? 1 : 0)
    }

    /// offset is where a view of the given phase lies, in widths of the view from its place: a view
    /// coming in starts past the edge it comes from, a view going out ends past the one it leaves by.
    static func offset(of phase: TransitionPhase, slide: SidebarSlide) -> CGFloat {
        switch phase {
        case .identity: 0
        case .willAppear: slide.insertion == .trailing ? 1 : -1
        case .didDisappear: slide.removal == .trailing ? 1 : -1
        }
    }
}

/// SidebarSlideEffect moves a view across by a number of its widths, which the slide animates
/// between the places of the transition, as a move does.
struct SidebarSlideEffect: GeometryEffect {
    var widths: CGFloat

    var animatableData: CGFloat {
        get { widths }
        set { widths = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: size.width * widths, y: 0))
    }
}
