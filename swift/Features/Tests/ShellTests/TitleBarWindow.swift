import AppKit
import Chat
import Composer
import DesignSystem
import FeatureCore
import Inspector
import Kit
import SwiftUI
import Testing

@testable import Shell

/// TitleBarWindow hosts the main window on a session in a window styled as the app styles it, the
/// inspector of the session shown.
@MainActor final class TitleBarWindow {
    let window: StyledWindow
    let navigation = Navigation(selection: .session("s1"))
    let size = CGSize(width: 1200, height: 800)
    private let probe = TitleBarProbe()
    private let host: NSView

    var controls: [CGRect] { probe.controls }
    var marks: [LayoutMark: CGRect] { probe.marks }

    /// titleBarHeight is the height of the title bar AppKit lays over the content.
    var titleBarHeight: CGFloat { window.frame.height - window.contentLayoutRect.height }

    /// laidOut hosts the window, its session titled title when given, and waits, up to a deadline,
    /// until it has laid out its header row; the tasks of the main actor run while the test waits,
    /// as in the app.
    static func laidOut(title: String? = nil) async throws -> TitleBarWindow {
        let window = try TitleBarWindow(title: title)
        try await window.settle {
            [.appName, .newSession, .viewSwitcher, .inspectorTitle, .inspectorToggle, .chatTitle].allSatisfy(
                $0.marks.keys.contains)
        }
        return window
    }

    /// settle lays the window out until done says so, up to a deadline.
    func settle(until done: (TitleBarWindow) -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !done(self), ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(done(self))
        // The frames of a transition settle a few frames after its last change.
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// trafficLights is the box of the traffic lights, from the top leading corner of the window.
    func trafficLights() throws -> CGRect {
        let close = try #require(window.standardWindowButton(.closeButton))
        let zoom = try #require(window.standardWindowButton(.zoomButton))
        let box = close.convert(close.bounds, to: nil).union(zoom.convert(zoom.bounds, to: nil))
        return CGRect(x: box.minX, y: window.frame.height - box.maxY, width: box.width, height: box.height)
    }

    /// letters is the box the glyphs of text set in style take in its line, laid at line: from the
    /// baseline, where the font sets it under the top of the line, up and down to the inked glyphs.
    static func letters(of text: String, inLine line: CGRect, style: TextStyle) -> CGRect {
        // The font the text style draws with, typeset here to find its glyphs.
        // swiftlint:disable:next design_system_fonts
        let font = NSFont.systemFont(ofSize: style.size, weight: style.weight == .bold ? .bold : .semibold)
        let typeset = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let ink = CTLineGetImageBounds(typeset, nil)
        let baseline = line.minY + font.ascender
        return CGRect(x: line.minX + ink.minX, y: baseline - ink.maxY, width: ink.width, height: ink.height)
    }

    private init(title: String?) throws {
        window = StyledWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        var sessions = PreviewFixtures.sessions()
        if let title { sessions[0].title = title }
        let store = Store(snapshot: StoreSnapshot(machines: [PreviewFixtures.machineID: .init(sessions: sessions)]))
        let probe = probe
        let root = HublooWindow(secrets: InMemorySecretStore()) { id in
            ChatScreen(sessionID: id, store: store, outbox: ComposerOutbox())
        } inspector: { id in
            InspectorScreen(sessionID: id, store: store)
        }
        .overlayPreferenceValue(TitleBarControls.self) { anchors in
            Color.clear.onGeometryChange(for: [CGRect].self) { proxy in
                let origin = proxy.frame(in: .global).origin
                return anchors.map { proxy[$0].offsetBy(dx: origin.x, dy: origin.y) }
            } action: {
                probe.controls = $0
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
    }
}

/// StyledWindow is a window whose style says it is in full screen while the test says so: a window
/// that is never shown cannot fill a screen.
@MainActor final class StyledWindow: NSWindow {
    var isInFullScreen = false

    override var styleMask: NSWindow.StyleMask {
        get { isInFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
        set { super.styleMask = newValue }
    }
}

@MainActor final class TitleBarProbe {
    var controls: [CGRect] = []
    var marks: [LayoutMark: CGRect] = [:]
}
