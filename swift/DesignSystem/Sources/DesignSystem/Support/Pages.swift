import Observation
import SwiftUI

/// PageSlide is the way one page takes the place of another, like the pages of a paged control: toward
/// the leading edge going on, to a page further right or a level down, toward the trailing edge going
/// back.
public enum PageSlide: Equatable, Sendable {
    /// forward goes on: the new page comes in from the trailing edge.
    case forward
    /// backward goes back: the new page comes in from the leading edge.
    case backward

    /// The edge the new page comes in from.
    public var insertion: Edge {
        self == .forward ? .trailing : .leading
    }

    /// The edge the old page leaves by.
    public var removal: Edge {
        self == .forward ? .leading : .trailing
    }
}

/// Pager is the page on screen and the way that brought it there. What shows a page sets it at once,
/// wherever the change comes from; the pager follows, so it knows which page it leaves and moves the
/// right way.
@MainActor @Observable
public final class Pager<Page: Hashable> {
    /// The page on screen, nil until the first one shows.
    public private(set) var shown: Page?
    /// The way the last change went, nil before the first one. A transition reads it while its page comes
    /// and goes, never to draw, so it is left out of the observation.
    @ObservationIgnored public private(set) var slide: PageSlide?

    public init() {}

    /// Puts page on screen: the first one shows in place, a later one goes the way slide says from the page
    /// it replaces.
    public func show(_ page: Page, slide: (_ from: Page, _ to: Page) -> PageSlide) {
        guard let shown else {
            self.shown = page
            return
        }
        guard shown != page else { return }
        self.slide = slide(shown, page)
        self.shown = page
    }
}

/// SlidingPages shows one page at a time, the next one pushing it out whole, whatever changed it: the views
/// of the sidebar and the levels under them. Where everything on screen moves together, it moves with
/// Motion.standard.
public struct SlidingPages<Page: Hashable, Content: View>: View {
    private let page: Page
    private let animation: Animation?
    private let slide: (Page, Page) -> PageSlide
    private let content: (Page) -> Content
    @State private var pager = Pager<Page>()

    /// The page of content, which goes the way slide says from one page to another; without an animation,
    /// it changes at once.
    public init(
        _ page: Page, animation: Animation? = Motion.standard,
        slide: @escaping (_ from: Page, _ to: Page) -> PageSlide, @ViewBuilder content: @escaping (Page) -> Content
    ) {
        self.page = page
        self.animation = animation
        self.slide = slide
        self.content = content
    }

    public var body: some View {
        let shown = pager.shown ?? page
        ZStack(alignment: .top) {
            // Each page in a stack of its own: a page whose body is a condition with transitions of its
            // own would otherwise pass them up as the transition of the whole page, in place of the slide.
            ZStack(alignment: .top) {
                content(shown)
            }
            .id(shown)
            .transition(SlidingPageTransition(pager: pager))
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
        .onChange(of: page, initial: true) { _, page in
            withAnimation(animation) { pager.show(page, slide: slide) }
        }
    }
}

/// SlidingPageTransition slides a page in or out along the slide of its pager. It reads the slide as the
/// page comes or goes, not when the page was last drawn: SwiftUI removes a view with the transition it was
/// last drawn with, which the change has made stale.
struct SlidingPageTransition<Page: Hashable>: Transition {
    let pager: Pager<Page>

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .modifier(PageSlideEffect(widths: Self.offset(of: phase, slide: pager.slide ?? .forward)))
            .opacity(phase.isIdentity ? 1 : 0)
    }

    /// offset is where a page of the given phase lies, in widths of the page from its place: a page coming
    /// in starts past the edge it comes from, a page going out ends past the one it leaves by.
    static func offset(of phase: TransitionPhase, slide: PageSlide) -> CGFloat {
        switch phase {
        case .identity: 0
        case .willAppear: slide.insertion == .trailing ? 1 : -1
        case .didDisappear: slide.removal == .trailing ? 1 : -1
        }
    }
}

/// PageSlideEffect moves a view across by a number of its widths, which the slide animates between the
/// places of the transition, as a move does.
struct PageSlideEffect: GeometryEffect {
    var widths: CGFloat

    var animatableData: CGFloat {
        get { widths }
        set { widths = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: size.width * widths, y: 0))
    }
}

/// ArrivingPages shows one page at a time in the centre of the window, whatever changed it: the page left
/// goes at once and the next one comes in from a short way along its slide, so two texts never lie over
/// each other. The card behind the pages stays where it is.
public struct ArrivingPages<Page: Hashable, Content: View>: View {
    private let page: Page
    private let first: PageSlide?
    private let slide: (Page, Page) -> PageSlide
    private let content: (Page) -> Content
    @State private var pager = Pager<Page>()

    /// The page of content, which comes in the way slide says from the page it replaces, the first one
    /// along first, or in place without it.
    public init(
        _ page: Page, first: PageSlide? = nil, slide: @escaping (_ from: Page, _ to: Page) -> PageSlide,
        @ViewBuilder content: @escaping (Page) -> Content
    ) {
        self.page = page
        self.first = first
        self.slide = slide
        self.content = content
    }

    public var body: some View {
        let shown = pager.shown ?? page
        content(shown)
            .arriving(pager.slide ?? first)
            .id(shown)
            .onChange(of: page, initial: true) { _, page in pager.show(page, slide: slide) }
    }
}

/// Trail remembers the page a view drew before the one it draws now, for pages that come in on their own as
/// they appear, with no container between them. Drawing the same page again changes nothing.
@MainActor
public final class Trail<Page: Hashable> {
    private var shown: Page?
    private var slide: PageSlide?

    public init() {}

    /// The way page came in, as slide says from the one before; nil for the first page.
    public func arrival(of page: Page, slide: (_ from: Page, _ to: Page) -> PageSlide?) -> PageSlide? {
        if let shown, shown != page { self.slide = slide(shown, page) }
        shown = page
        return self.slide
    }
}

extension View {
    /// Fades the view in as it appears, from a short way along slide, or in place without one: what takes
    /// the place of something else on a card that stays. Where arrives is false, it shows at once.
    public func arriving(_ slide: PageSlide? = nil, arrives: Bool = true) -> some View {
        modifier(Arrival(slide: slide, arrives: arrives))
    }
}

private struct Arrival: ViewModifier {
    let slide: PageSlide?
    @State private var hasArrived: Bool

    init(slide: PageSlide?, arrives: Bool) {
        self.slide = slide
        _hasArrived = State(initialValue: !arrives)
    }

    func body(content: Content) -> some View {
        content
            .opacity(hasArrived ? 1 : 0)
            .offset(x: hasArrived ? 0 : start)
            .onAppear {
                guard !hasArrived else { return }
                withAnimation(Motion.standard) { hasArrived = true }
            }
    }

    /// start is where the view comes from.
    private var start: CGFloat {
        switch slide {
        case .forward: Spacing.xl
        case .backward: -Spacing.xl
        case nil: 0
        }
    }
}
