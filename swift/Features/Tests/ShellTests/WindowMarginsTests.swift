import AppKit
import Chat
import Composer
import DesignSystem
import FeatureCore
import Kit
import SwiftUI
import Testing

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
}

/// MeasuredWindow hosts the main window, on a session, in a window styled as the hidden title bar
/// of the app styles it, laid out and drawn off screen: it is never ordered front.
@MainActor private final class MeasuredWindow {
    let size = CGSize(width: 1200, height: 800)
    private let window: NSWindow
    private let host: NSView
    private let probe = Probe()

    var card: CGRect { probe.card }
    var inspector: CGRect { probe.inspector }
    var marks: [LayoutMark: CGRect] { probe.marks }

    init(inspectorShown: Bool = true) throws {
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        let store = PreviewFixtures.store()
        let probe = probe
        let navigation = Navigation(selection: .session("s1"))
        if !inspectorShown { navigation.toggleInspector() }
        let root = HublooWindow(secrets: InMemorySecretStore()) { id in
            ChatScreen(sessionID: id, store: store, outbox: ComposerOutbox())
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
        for _ in 0..<50
        where probe.marks[.chatTitle] == nil || probe.marks[.chatComposer] == nil
            || (inspectorShown && probe.inspector == .zero)
        {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: .now.addingTimeInterval(0.01))
        }
        host.layoutSubtreeIfNeeded()
        try #require(probe.card != .zero)
    }

    /// paintedCard is the rectangle the surface of the card covers once drawn, found by walking
    /// from inside the card out to where the colour of its surface stops.
    func paintedCard() -> CGRect? {
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        func color(_ point: CGPoint) -> NSColor? {
            bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
        }
        // The left edge, past the round corner, holds no text: only the surface is drawn there.
        let column = card.minX + Radius.card
        guard let surface = color(CGPoint(x: column, y: card.midY)) else { return nil }
        func isSurface(_ point: CGPoint) -> Bool {
            guard let other = color(point) else { return false }
            return abs(other.redComponent - surface.redComponent) < 0.01
                && abs(other.greenComponent - surface.greenComponent) < 0.01
                && abs(other.blueComponent - surface.blueComponent) < 0.01
        }
        let step = 1 / scale
        var top = card.midY
        while top - step >= 0, isSurface(CGPoint(x: column, y: top - step)) { top -= step }
        var bottom = card.midY
        while bottom + step < size.height, isSurface(CGPoint(x: column, y: bottom + step)) { bottom += step }
        var trailing = column
        while trailing + step < size.width, isSurface(CGPoint(x: trailing + step, y: card.midY)) { trailing += step }
        return CGRect(x: card.minX, y: top, width: trailing + step - card.minX, height: bottom + step - top)
    }
}

/// Probe receives the frames the window reports as it lays out.
@MainActor private final class Probe {
    var card = CGRect.zero
    var inspector = CGRect.zero
    var marks: [LayoutMark: CGRect] = [:]
}
