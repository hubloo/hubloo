import AppKit
import Chat
import Composer
import DesignSystem
import FeatureCore
import Kit
import SwiftUI
import Testing

@testable import Shell

/// TitleBarEventTests double click the top of the main window as the app lays it, in a window
/// styled as the app's, placed on the main screen but never ordered in. The clicks are events of
/// AppKit dispatched by the application, as a click of the mouse is, so they go through the
/// monitor of the watcher the window holds.
@MainActor @Suite struct TitleBarEventTests {
    /// Where the top of the window is clicked, in points from its top leading corner.
    enum Spot: String, CaseIterable, Sendable {
        case sidebar, appName, chat, inspector

        func point(in size: CGSize) -> CGPoint {
            switch self {
            // Over the header row, above the name of the app.
            case .sidebar: CGPoint(x: 120, y: 6)
            // On the name of the app, beside the traffic lights.
            case .appName: CGPoint(x: 120, y: Size.titleBar / 2)
            // Over the top of the card of the chat, beside its title.
            case .chat: CGPoint(x: size.width / 2 + 60, y: 14)
            // Over the header of the inspector, between "Session" and the button of the inspector.
            case .inspector: CGPoint(x: size.width - 60, y: Size.titleBar / 2)
            }
        }
    }

    @Test(arguments: Spot.allCases, ["Maximize", "Fill"])
    func aDoubleClickOnTheTopFillsTheScreenThenGoesBack(_ spot: Spot, _ choice: String) async throws {
        let app = try await AppWindow.laidOut(choice: choice)
        let before = app.window.frame
        let screen = try #require(app.window.screen ?? NSScreen.main).visibleFrame

        app.doubleClick(at: spot.point(in: app.size))
        #expect(app.window.frame == screen, "\(spot): \(app.window.frame), screen \(screen)")

        app.doubleClick(at: spot.point(in: app.size))
        #expect(app.window.frame == before, "\(spot): \(app.window.frame), before \(before)")
    }

    @Test func aDoubleClickMinimizesWhenTheMacSaysSo() async throws {
        let app = try await AppWindow.laidOut(choice: "Minimize")
        let before = app.window.frame
        app.doubleClick(at: Spot.sidebar.point(in: app.size))
        #expect(app.minimized == 1)
        #expect(app.window.frame == before)
    }

    @Test func aDoubleClickDoesNothingWhenTheMacSaysSo() async throws {
        let app = try await AppWindow.laidOut(choice: "None")
        let before = app.window.frame
        app.doubleClick(at: Spot.sidebar.point(in: app.size))
        #expect(app.minimized == 0)
        #expect(app.window.frame == before)
    }

    @Test func aDoubleClickUnderTheTopOrOnAControlOfTheRowLeavesTheWindow() async throws {
        let app = try await AppWindow.laidOut(choice: "Maximize")
        let before = app.window.frame
        // On the switcher of the sidebar, under the header row.
        app.doubleClick(at: CGPoint(x: 40, y: ShellLayout.titleBarStrip + 14))
        #expect(app.window.frame == before)
        // On the title of the chat, the "+" and the button of the inspector, which take their own
        // clicks.
        #expect(app.watcher.controls.count == 3, "\(app.watcher.controls)")
        for control in app.watcher.controls {
            app.doubleClick(at: CGPoint(x: control.midX, y: control.midY))
            #expect(app.window.frame == before, "\(control)")
        }
    }

    @Test func theWindowMovesAsItFillsTheScreenOnlyWithTheAnimations() async throws {
        // The Mac may ask to reduce the motion, as the runners of CI do.
        let moving = try await AppWindow.laidOut(choice: "Maximize")
        #expect(moving.watcher.animates == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let still = try await AppWindow.laidOut(choice: "Maximize", animations: false)
        #expect(!still.watcher.animates)
    }

    @Test func theWatcherSpansTheWindowFromItsTop() async throws {
        let app = try await AppWindow.laidOut(choice: "Maximize")
        let span = app.watcher.convert(app.watcher.bounds, to: nil)
        #expect(span.maxY == app.window.frame.height, "watcher \(span) in a window of \(app.window.frame.size)")
    }
}

/// AppWindow hosts the main window on a session, in a window styled as the app's, on the main
/// screen and never ordered in, its watcher reading the choice of the test rather than the
/// preferences of the Mac, which the test leaves alone.
@MainActor private final class AppWindow {
    let size = CGSize(width: 1100, height: 720)
    let window: NSWindow
    private(set) var watcher: TitleBarWatcher
    private let host: NSView
    private(set) var minimized = 0

    /// laidOut lays the window out and waits until its watcher knows the controls of the title bar.
    static func laidOut(choice: String, animations: Bool = true) async throws -> AppWindow {
        let app = try AppWindow(choice: choice, animations: animations)
        let deadline = ContinuousClock.now + .seconds(5)
        while app.watcher.controls.count < 3, ContinuousClock.now < deadline {
            app.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(app.watcher.controls.count == 3)
        return app
    }

    /// doubleClick posts the second press of a double click at point, from the top leading corner
    /// of the window, through the application, as the mouse does.
    func doubleClick(at point: CGPoint) {
        guard
            let event = NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: point.x, y: window.frame.height - point.y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1)
        else { return }
        NSApplication.shared.sendEvent(event)
    }

    private init(choice: String, animations: Bool) throws {
        let screen = try #require(NSScreen.main).visibleFrame
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: screen.minX + 40, y: screen.minY + 40), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        let store = PreviewFixtures.store()
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.appearance.animations = animations }
        let root = HublooWindow(secrets: InMemorySecretStore()) { id in
            ChatScreen(sessionID: id, store: store, outbox: ComposerOutbox())
        } inspector: { _ in
            Color.clear
        }
        .previewEnvironment(.light, store: store, settings: settings, navigation: Navigation(selection: .session("s1")))
        let host = NSHostingView(rootView: root)
        window.contentView = host
        self.host = host
        host.layoutSubtreeIfNeeded()
        watcher = try #require(Self.watcher(in: host))
        watcher.choice = { TitleBarAction.from(action: choice, miniaturizes: nil) }
        watcher.minimize = { [weak self] _ in self?.minimized += 1 }
    }

    private static func watcher(in view: NSView) -> TitleBarWatcher? {
        if let watcher = view as? TitleBarWatcher { return watcher }
        return view.subviews.lazy.compactMap { watcher(in: $0) }.first
    }
}
