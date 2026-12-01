import AppKit
import SwiftUI
import Testing
import XCTest

@testable import Shell

/// TitleBarWatcherTests put the watcher in a window that is never ordered in.
@MainActor @Suite struct TitleBarWatcherTests {
    @Test func aDoubleClickOnTheStripZoomsTheWindow() throws {
        let (window, watcher) = try Self.watched()
        let before = window.frame
        watcher.handle(try Self.click(atStrip: 35, count: 2, in: window))
        #expect(window.frame != before)
        watcher.handle(try Self.click(atStrip: 35, count: 2, in: window))
        #expect(window.frame == before)
    }

    @Test func aSingleClickOrAClickBelowTheStripLeavesTheWindow() throws {
        let (window, watcher) = try Self.watched()
        let before = window.frame
        watcher.handle(try Self.click(atStrip: 35, count: 1, in: window))
        watcher.handle(try Self.click(atStrip: 200, count: 2, in: window))
        #expect(window.frame == before)
    }

    @Test func aDoubleClickOnAWindowInFullScreenLeavesItToTheWindow() throws {
        let screen = try #require(NSScreen.main).frame
        let window = FullScreenWindow(contentRect: screen)
        let watcher = try Self.watch(window)
        let before = window.frame
        let click = try Self.click(atStrip: 10, count: 2, in: window)
        #expect(!watcher.handle(click))
        // Dispatched as the mouse does, through the monitor of the watcher.
        NSApplication.shared.sendEvent(click)
        #expect(window.frame == before)
    }

    @Test func aWindowMovedAfterItFilledTheScreenNoLongerGoesBack() throws {
        let (window, watcher) = try Self.watched()
        let screen = try #require(window.screen ?? NSScreen.main).visibleFrame
        watcher.handle(try Self.click(atStrip: 35, count: 2, in: window))
        #expect(window.frame == screen)
        // The user moves the window, then lays it over the screen again.
        window.setFrame(screen.insetBy(dx: 40, dy: 40), display: false)
        window.setFrame(screen, display: false)
        watcher.handle(try Self.click(atStrip: 35, count: 2, in: window))
        // Not the frame it had before the first double click: the one of the fallback, centred.
        #expect(window.frame.midX == screen.midX)
        #expect(window.frame.size != CGSize(width: 400, height: 300))
    }

    @Test func theWatcherStopsAsItsWindowClosesAndAgainAsItIsShown() throws {
        let (window, watcher) = try Self.watched()
        #expect(watcher.isWatching)
        window.close()
        #expect(!watcher.isWatching)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(watcher.isWatching)
    }

    @Test func theWatcherStartsAgainAsItsWindowComesIntoViewWithoutTheKeyboard() throws {
        let window = ShownWindow()
        let watcher = try Self.watch(window)
        window.close()
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(!watcher.isWatching)
        window.isShown = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(watcher.isWatching)
    }

    @Test func theWatcherStopsAsItLeavesItsWindow() throws {
        let (_, watcher) = try Self.watched()
        watcher.removeFromSuperview()
        #expect(!watcher.isWatching)
    }

    /// watched lays a watcher over a window of the main screen, never ordered in, which zooms on a
    /// double click whatever the Mac running the tests chose.
    static func watched() throws -> (NSWindow, TitleBarWatcher) {
        let screen = try #require(NSScreen.main).visibleFrame
        let window = NSWindow(
            contentRect: CGRect(x: screen.minX + 20, y: screen.minY + 20, width: 400, height: 300),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        return (window, try watch(window))
    }

    /// watch lays a watcher over window.
    static func watch(_ window: NSWindow) throws -> TitleBarWatcher {
        window.isReleasedWhenClosed = false
        let watcher = TitleBarWatcher(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        watcher.stripHeight = 40
        watcher.choice = { .zoom }
        window.contentView = watcher
        return watcher
    }

    /// click is a click of count clicks at depth points under the top of the window.
    static func click(atStrip depth: CGFloat, count: Int, in window: NSWindow) throws -> NSEvent {
        let height = try #require(window.contentView).bounds.height
        return try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: 300, y: height - depth), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1))
    }
}

/// FullScreenWindow tells it is in full screen, never ordered in.
private final class FullScreenWindow: NSWindow {
    override var styleMask: NSWindow.StyleMask {
        get { super.styleMask.union(.fullScreen) }
        set { super.styleMask = newValue }
    }

    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect, styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
    }
}

/// ShownWindow tells it is in view when the test says so, never ordered in.
private final class ShownWindow: NSWindow {
    var isShown = false

    override var isVisible: Bool { isShown }
    override var occlusionState: NSWindow.OcclusionState { isShown ? .visible : [] }

    init() {
        super.init(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 300),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
    }
}

/// TitleBarWatcherReleaseTests free a window and its watcher as the harnesses of the windows do: in
/// the teardown of XCTest, on the main actor, where the job's autorelease pool frees the view.
final class TitleBarWatcherReleaseTests: XCTestCase {
    @MainActor private static var windows: [NSWindow] = []
    @MainActor private static weak var watcher: TitleBarWatcher?

    override func tearDown() async throws {
        await MainActor.run {
            for window in Self.windows { window.contentView = nil }
            Self.windows = []
        }
        let freed = await MainActor.run { Self.watcher == nil }
        XCTAssertTrue(freed)
    }

    func testAWatcherFreedInATeardownOnTheMainActor() async {
        await MainActor.run {
            let window = NSWindow(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 300),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let content = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
            let watcher = TitleBarWatcher(frame: content.bounds)
            content.addSubview(watcher)
            window.contentView = content
            Self.watcher = watcher
            Self.windows.append(window)
            XCTAssertTrue(watcher.isWatching)
        }
    }
}

/// TitleBarDoubleClickReleaseTests free the watcher as the app lays it, in SwiftUI, from the
/// teardown of XCTest on the main actor, then let XCTest drain the main queue.
final class TitleBarDoubleClickReleaseTests: XCTestCase {
    @MainActor private static var windows: [NSWindow] = []
    @MainActor private static weak var watcher: TitleBarWatcher?

    override func tearDown() async throws {
        await MainActor.run {
            for window in Self.windows { window.contentView = nil }
            Self.windows = []
        }
        let drained = expectation(description: "the main queue drains")
        drained.isInverted = true
        await fulfillment(of: [drained], timeout: 0.1)
        let freed = await MainActor.run { Self.watcher == nil }
        XCTAssertTrue(freed)
    }

    func testAHostedWatcherFreedInATeardownOnTheMainActor() async {
        await MainActor.run {
            let window = NSWindow(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 300),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(
                rootView: GeometryReader { _ in TitleBarDoubleClick(stripHeight: 40, controls: [], animates: false) })
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            Self.watcher = Self.watcher(in: host)
            Self.windows.append(window)
            XCTAssertEqual(Self.watcher?.isWatching, true)
        }
    }

    @MainActor private static func watcher(in view: NSView) -> TitleBarWatcher? {
        if let watcher = view as? TitleBarWatcher { return watcher }
        return view.subviews.lazy.compactMap { watcher(in: $0) }.first
    }
}
