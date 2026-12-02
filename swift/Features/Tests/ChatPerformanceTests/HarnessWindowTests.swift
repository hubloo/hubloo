import AppKit
import DesignSystem
import FeatureTesting
import XCTest

@testable import Chat

/// The window of a harness never shows on a screen, whatever moves or sizes it, and a press never
/// waits for an event nobody makes.
@MainActor
final class HarnessWindowTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run {
            ChatHarness.closeAll()
            Zoom.apply(.actualSize)
        }
    }

    func testAWindowOfAHarnessStaysOffEveryScreenWhateverMovesIt() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first, "a Mac with a screen")
        let window = HarnessWindow(size: ChatHarness.wideWindow)
        defer { window.orderOut(nil) }
        XCTAssertFalse(window.isOnAScreen, "made")
        window.orderFrontRegardless()
        XCTAssertFalse(window.isOnAScreen, "ordered in")
        window.setFrameOrigin(screen.frame.origin)
        XCTAssertFalse(window.isOnAScreen, "moved onto a screen")
        window.setFrameTopLeftPoint(CGPoint(x: screen.frame.minX, y: screen.frame.maxY))
        XCTAssertFalse(window.isOnAScreen, "moved by its top")
        window.setFrame(screen.frame, display: true)
        XCTAssertFalse(window.isOnAScreen, "given the frame of a screen")
        window.setContentSize(CGSize(width: 800, height: 600))
        XCTAssertFalse(window.isOnAScreen, "resized")
        XCTAssertFalse(window.isOnAScreen(after: window.constrainFrameRect(screen.frame, to: screen)), "constrained")
    }

    func testAChatOpenedResizedAndZoomedStaysOffEveryScreen() throws {
        let harness = ChatHarness(itemCount: 100)
        harness.open(size: ChatHarness.wideWindow)
        let window = try XCTUnwrap(harness.window as? HarnessWindow)
        XCTAssertFalse(window.isOnAScreen, "opened")
        _ = harness.resize(step: 40, span: 200, frames: 6)
        XCTAssertFalse(window.isOnAScreen, "resized")
        _ = harness.zoom(to: Zoom(percent: 150), framesAfter: 2)
        XCTAssertFalse(window.isOnAScreen, "zoomed")
    }

    func testAPressPastTheEventsTheHarnessMadeNeverWaitsForTheQueue() {
        let window = HarnessWindow(size: CGSize(width: 400, height: 300))
        defer { window.orderOut(nil) }
        // A view that follows a press asks for its lift: it comes at once, rather than from a queue
        // nothing fills.
        XCTAssertEqual(window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged])?.type, .leftMouseUp)
        XCTAssertNil(window.nextEvent(matching: .keyDown), "nothing else comes")
    }
}

extension OffscreenWindow {
    /// Whether a frame stands on a screen.
    fileprivate func isOnAScreen(after frame: CGRect) -> Bool {
        NSScreen.screens.contains { $0.frame.intersects(frame) }
    }
}
