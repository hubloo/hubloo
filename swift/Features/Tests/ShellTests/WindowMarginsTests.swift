import AppKit
import Chat
import Composer
import DesignSystem
import FeatureCore
import FeatureTesting
import SwiftUI
import Testing

@testable import Kit
@testable import Shell

/// WindowMarginsTests lay the main window out as the app shows it, its title bar hidden over the
/// content, and measure where the card of the chat is drawn: its margins to the window and the room
/// its title and its composer have inside it.
@MainActor @Suite struct WindowMarginsTests {
    @Test func theCardHasTheSameMarginOnItsThreeFreeEdges() throws {
        let window = try MeasuredWindow()
        let painted = try #require(window.paintedCard())
        let top = painted.minY
        let bottom = window.size.height - painted.maxY
        let trailing = window.inspector.minX - painted.maxX
        #expect(abs(top - ShellLayout.gutter) <= 1, "top margin \(top)")
        #expect(abs(bottom - ShellLayout.gutter) <= 1, "bottom margin \(bottom)")
        #expect(abs(trailing - ShellLayout.gutter) <= 1, "trailing margin \(trailing)")
    }

    @Test func theCardIsLaidWithinItsMargins() throws {
        let window = try MeasuredWindow()
        #expect(window.card.minY == ShellLayout.gutter)
        #expect(window.size.height - window.card.maxY == ShellLayout.gutter)
        #expect(window.inspector.minX - window.card.maxX == ShellLayout.gutter)
    }

    @Test func theCardRunsToTheEdgeOfTheWindowWhileTheInspectorIsHidden() throws {
        let window = try MeasuredWindow(inspectorShown: false)
        let painted = try #require(window.paintedCard())
        #expect(window.inspector == .zero)
        #expect(window.size.width - window.card.maxX == ShellLayout.gutter)
        #expect(abs(window.size.width - painted.maxX - ShellLayout.gutter) <= 1, "trailing margin \(painted)")
        #expect(abs(painted.minY - ShellLayout.gutter) <= 1, "top margin \(painted)")
    }

    @Test func theTitleIsCentredOnTheHeaderRowAndTheComposerKeepsItsRoom() throws {
        let window = try MeasuredWindow()
        let title = try #require(window.marks[.chatTitle])
        let composer = try #require(window.marks[.chatComposer])
        #expect(abs(title.midY - Size.titleBar / 2) <= 0.5, "title \(title)")
        #expect(window.card.maxY - composer.maxY == Spacing.l, "composer \(composer)")
    }

    @Test func theTitleStandsCentredBetweenTheTopOfTheCardAndTheConversation() throws {
        let window = try MeasuredWindow(awaiting: [.conversation])
        let title = try #require(window.marks[.chatTitle])
        let conversation = try #require(window.marks[.conversation])
        let band = (window.card.minY + conversation.minY) / 2
        #expect(
            abs(title.midY - band) <= 0.5, "title \(title), card \(window.card), conversation \(conversation)")
    }

    /// The widths of the window measured: the first launch, a laptop, and a Studio Display.
    nonisolated static let widths: [CGFloat] = [Size.windowWidth, 1_600, 2_560]

    @Test(arguments: widths)
    func theConversationRunsTheWidthOfTheCardLessItsSides(width: CGFloat) throws {
        let window = try MeasuredWindow(width: width, store: Self.conversation())
        let rows = window.rowContents()
        try #require(!rows.isEmpty, "no row shown")
        for row in rows {
            #expect(abs(row.minX - (window.card.minX + Spacing.chatSide)) <= 1, "row \(row) in card \(window.card)")
            #expect(abs(row.maxX - (window.card.maxX - Spacing.chatSide)) <= 1, "row \(row) in card \(window.card)")
        }
    }

    @Test(arguments: widths)
    func theComposerKeepsItsWidthUnderAWideConversation(width: CGFloat) throws {
        let window = try MeasuredWindow(width: width, store: Self.conversation())
        let composer = try #require(window.marks[.chatComposer])
        let card = window.card
        // At most as wide as its own width, centred in the card, its sides kept in a narrow one.
        #expect(abs(composer.width - min(Size.composer, card.width - Spacing.xl * 2)) <= 0.5, "composer \(composer)")
        #expect(abs(composer.midX - card.midX) <= 0.5, "composer \(composer) in card \(card)")
        #expect(card.maxY - composer.maxY == Spacing.l, "composer \(composer)")
    }

    @Test(arguments: widths)
    func theLinesAboveTheComposerStandOverTheStartOfItsBubble(width: CGFloat) throws {
        let store = Self.conversation()
        Self.think(in: store)
        let window = try MeasuredWindow(width: width, store: store, awaiting: [.composerLines])
        let lines = try #require(window.marks[.composerLines])
        let composer = try #require(window.marks[.chatComposer])
        // The first of the composer, from the start of its bubble, as wide as their pills alone.
        #expect(abs(lines.minY - composer.minY) <= 0.5, "lines \(lines), composer \(composer)")
        #expect(abs(lines.minX - composer.minX) <= 0.5, "lines \(lines), composer \(composer)")
        #expect(lines.maxX < composer.maxX, "lines \(lines), composer \(composer)")
    }

    @Test func theLineOfALostConnectionStandsAboveTheComposerToo() throws {
        let store = Self.conversation()
        store.apply(.state(.reconnecting(attempt: 3, next: .now + 20)), from: PreviewFixtures.machineID)
        let window = try MeasuredWindow(store: store, awaiting: [.composerLines])
        let lines = try #require(window.marks[.composerLines])
        let composer = try #require(window.marks[.chatComposer])
        #expect(abs(lines.minY - composer.minY) <= 0.5, "lines \(lines), composer \(composer)")
    }

    @Test func theConversationRunsUnderTheLinesAndTheWheelBesideThemReachesIt() throws {
        let store = Self.conversation(sentences: 400)
        Self.think(in: store)
        let window = try MeasuredWindow(width: 2_560, store: store, awaiting: [.composerLines])
        let lines = try #require(window.marks[.composerLines])
        let composer = try #require(window.marks[.chatComposer])
        let scrollView = try #require(window.scrollConversationToTop())
        // Beside the composer, along its lines, the text of the conversation shows: no surface is
        // laid under them, which would hide the glass of the composer too. The shadow of the glass
        // stays out of the measure. The text right above them tells the drawing holds the
        // conversation at all.
        let left = window.card.minX + Spacing.chatSide
        let width = composer.minX - Spacing.xl - left
        let above = CGRect(x: left, y: lines.minY - Spacing.xl, width: width, height: Spacing.xl)
        let beside = CGRect(x: left, y: lines.minY, width: width, height: lines.height)
        var painted = window.painted()
        func showsText(in rect: CGRect) -> Bool {
            painted.map { painted in window.points(in: rect).contains { !painted.isSurface($0) } } ?? false
        }
        runMainLoop(slice: 0.01) {
            painted = window.painted()
            return showsText(in: above) && showsText(in: beside)
        }
        #expect(showsText(in: above), "no text of the conversation drawn")
        #expect(showsText(in: beside), "no text drawn beside the lines")
        let clip = scrollView.contentView.bounds
        let document = try #require(scrollView.documentView)
        #expect(clip.minY <= -scrollView.contentInsets.top + 1, "the conversation left its top: \(clip)")
        #expect(clip.maxY < document.frame.height, "the conversation ends above the composer")
        // A press or the wheel beside the lines reaches the conversation.
        let hit = window.hitView(at: CGPoint(x: beside.midX, y: beside.midY))
        #expect(hit?.isDescendant(of: scrollView) == true, "hit \(String(describing: hit))")
    }

    @Test func theComposerShowsNoLineWhileTheAgentRests() throws {
        let window = try MeasuredWindow(store: Self.conversation())
        #expect(window.marks[.composerLines] == nil)
    }

    /// Tells the store that the agent of s1 thinks, as the stream of its machine does.
    static func think(in store: Store) {
        store.apply(
            .live(
                .with {
                    $0.sessionID = "s1"; $0.activity = .with { $0.phase = .thinking }
                }),
            from: PreviewFixtures.machineID)
        store.flushLive()
    }

    /// A store whose session s1 holds a conversation: a message and an answer of the given number of
    /// sentences.
    static func conversation(sentences: Int = 40) -> Store {
        let answer = String(repeating: "The middleware checks the token before every route. ", count: sentences)
        let items = ["Move the auth into a middleware", answer].enumerated().map { index, text in
            Hubloo_V1_Item.with {
                $0.id = "itm_\(index)"
                $0.sessionID = "s1"
                $0.position = Int64(index + 1)
                if index == 0 {
                    $0.userMessage = .with { $0.text = text }
                } else {
                    $0.agentText = .with { $0.text = text }
                }
            }
        }
        return Store(
            snapshot: StoreSnapshot(machines: [
                PreviewFixtures.machineID: .init(
                    sessions: PreviewFixtures.sessions(), items: ["s1": items], itemScopes: ["s1": .main])
            ]))
    }
}

/// MeasuredWindow hosts the main window, on a session, in a window styled as the hidden title bar
/// of the app styles it, laid out and drawn off screen: it is never ordered front.
@MainActor private final class MeasuredWindow {
    let size: CGSize
    private let window: NSWindow
    private let host: NSView
    private let probe = Probe()

    var card: CGRect { probe.card }
    var inspector: CGRect { probe.inspector }
    var marks: [LayoutMark: CGRect] { probe.marks }

    /// The window of the given width, on the session s1 of store, once it laid out the title, the
    /// composer and the marks of awaiting.
    init(
        width: CGFloat = 1200, inspectorShown: Bool = true, store: Store = PreviewFixtures.store(),
        awaiting: [LayoutMark] = []
    ) throws {
        size = CGSize(width: width, height: 800)
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        let probe = probe
        let navigation = Navigation(selection: .session("s1"))
        if !inspectorShown { navigation.toggleInspector() }
        let root = HublooWindow(secrets: InMemorySecretStore()) { id in
            ChatScreen(sessionID: id, store: store)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: {
                    probe.card = $0
                }
        } inspector: { _ in
            Color.clear
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: {
                    probe.inspector = $0
                }
        }
        .overlayPreferenceValue(LayoutMarks.self) { anchors in
            Color.clear.onGeometryChange(for: [LayoutMark: CGRect].self) { proxy in
                let origin = proxy.frame(in: .global).origin
                return anchors.mapValues { proxy[$0].offsetBy(dx: origin.x, dy: origin.y) }
            } action: {
                probe.marks = $0
            }
        }
        .previewEnvironment(.light, store: store, navigation: navigation)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        self.host = host
        runMainLoop(slice: 0.01) {
            host.layoutSubtreeIfNeeded()
            return probe.marks[.chatTitle] != nil && probe.marks[.chatComposer] != nil
                && awaiting.allSatisfy { probe.marks[$0] != nil } && (!inspectorShown || probe.inspector != .zero)
        }
        host.layoutSubtreeIfNeeded()
        try #require(probe.card != .zero)
    }

    /// rowContents is where the rows of the conversation lay their content, across the window,
    /// once they show: each row drawn, from the start of its layout to its end.
    func rowContents() -> [CGRect] {
        var rows: [CGRect] = []
        runMainLoop(slice: 0.01) {
            host.layoutSubtreeIfNeeded()
            rows = Self.views(in: host).compactMap { $0 as? RowCanvas }
                .filter { !$0.isHidden && $0.rowLayout.width > 1 && !$0.rowLayout.items.isEmpty }
                .map { canvas in
                    let content = CGRect(
                        origin: canvas.contentOrigin, size: CGSize(width: canvas.rowLayout.width, height: 1))
                    return canvas.convert(content, to: nil)
                }
            return !rows.isEmpty
        }
        return rows
    }

    /// scrollConversationToTop moves the clip of the conversation to its first row and gives its
    /// scroll view.
    func scrollConversationToTop() -> NSScrollView? {
        let scrollView = Self.views(in: host).compactMap { $0 as? NSScrollView }
            .first { $0.documentView?.subviews.contains { $0 is RowCanvas } == true }
        guard let scrollView else { return nil }
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: -scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        host.layoutSubtreeIfNeeded()
        return scrollView
    }

    /// hitView is the view a press or the wheel at point, in the window, reaches.
    func hitView(at point: CGPoint) -> NSView? {
        guard let superview = host.superview else { return nil }
        return host.hitTest(host.convert(point, to: superview))
    }

    /// points are the points of rect, one per point of the window.
    func points(in rect: CGRect) -> [CGPoint] {
        stride(from: rect.minX, to: rect.maxX, by: 1).flatMap { column in
            stride(from: rect.minY, to: rect.maxY, by: 1).map { CGPoint(x: column, y: $0) }
        }
    }

    private static func views(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { views(in: $0) }
    }

    /// paintedCard is the rectangle the surface of the card covers once drawn, found by walking
    /// from inside the card out to where the colour of its surface stops.
    func paintedCard() -> CGRect? {
        guard let painted = painted() else { return nil }
        let column = card.minX + Radius.card
        let step = painted.step
        var top = card.midY
        while top - step >= 0, painted.isSurface(CGPoint(x: column, y: top - step)) { top -= step }
        var bottom = card.midY
        while bottom + step < size.height, painted.isSurface(CGPoint(x: column, y: bottom + step)) {
            bottom += step
        }
        var trailing = column
        while trailing + step < size.width, painted.isSurface(CGPoint(x: trailing + step, y: card.midY)) {
            trailing += step
        }
        return CGRect(x: card.minX, y: top, width: trailing + step - card.minX, height: bottom + step - top)
    }

    /// painted draws the window and tells, of a point, whether the surface of the card covers it,
    /// and the size of a pixel, in points.
    func painted() -> (isSurface: (CGPoint) -> Bool, step: CGFloat)? {
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        // Where the title bar crosses the conversation, macOS lays an edge effect over the top of
        // its scroll view, which masks the scroll view through a portal. A drawing of the view
        // cannot render the portal, and the mask then clears the whole conversation from it: the
        // drawing leaves those effects out.
        let edgeEffects = Self.views(in: host).compactMap { $0 as? NSScrollView }.flatMap { scrollView in
            let kept: [NSView?] = [scrollView.contentView, scrollView.verticalScroller, scrollView.horizontalScroller]
            return scrollView.subviews.filter { view in !view.isHidden && !kept.contains { $0 === view } }
        }
        for effect in edgeEffects { effect.isHidden = true }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        for effect in edgeEffects { effect.isHidden = false }
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        func color(_ point: CGPoint) -> NSColor? {
            bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
        }
        // The left edge, past the round corner, holds no text: only the surface is drawn there.
        guard let surface = color(CGPoint(x: card.minX + Radius.card, y: card.midY)) else { return nil }
        func isSurface(_ point: CGPoint) -> Bool {
            guard let other = color(point) else { return false }
            return abs(other.redComponent - surface.redComponent) < 0.01
                && abs(other.greenComponent - surface.greenComponent) < 0.01
                && abs(other.blueComponent - surface.blueComponent) < 0.01
        }
        return (isSurface, 1 / scale)
    }
}

/// Probe receives the frames the window reports as it lays out.
@MainActor private final class Probe {
    var card = CGRect.zero
    var inspector = CGRect.zero
    var marks: [LayoutMark: CGRect] = [:]
}
