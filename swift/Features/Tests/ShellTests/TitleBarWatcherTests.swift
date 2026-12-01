import AppKit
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

    @Test func theWatcherStopsAsItsWindowClosesAndAgainAsItIsShown() throws {
        let (window, watcher) = try Self.watched()
        #expect(watcher.isWatching)
        window.close()
        #expect(!watcher.isWatching)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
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
        window.isReleasedWhenClosed = false
        let watcher = TitleBarWatcher(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        watcher.stripHeight = 40
        let preferences = try #require(UserDefaults(suiteName: "TitleBarWatcherTests"))
        preferences.set("Maximize", forKey: "AppleActionOnDoubleClick")
        watcher.preferences = preferences
        window.contentView = watcher
        return (window, watcher)
    }

    /// click is a click of count clicks at depth points under the top of the window, under the
    /// title bar of AppKit, which zooms on its own.
    static func click(atStrip depth: CGFloat, count: Int, in window: NSWindow) throws -> NSEvent {
        let height = try #require(window.contentView).bounds.height
        return try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: 300, y: height - depth), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1))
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
