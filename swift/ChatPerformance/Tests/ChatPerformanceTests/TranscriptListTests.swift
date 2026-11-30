import AppKit
import FeatureTesting
import XCTest

/// The list of the conversation in a window, on a long session: what it holds and where it
/// scrolls. These run in every build, since they check behavior rather than time.
@MainActor
final class TranscriptListTests: XCTestCase {
    /// Less than the height of any row of the conversation.
    static let rowHeight: CGFloat = 40

    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    func testOpensOnTheLastRowsAtTheBottom() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settle()
        let scrollView = try XCTUnwrap(harness.scrollView)
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1)
        // A long session holds its last page alone: far less than its 600 items.
        XCTAssertLessThan(try XCTUnwrap(scrollView.documentView).frame.height, scrollView.frame.height * 20)
    }

    func testBringsThePageAboveWhenTheReaderReachesTheTop() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settle()
        let document = try XCTUnwrap(harness.scrollView?.documentView)
        let height = document.frame.height
        _ = harness.scroll(by: -height, frames: 1)
        harness.settle()
        let extended = document.frame.height
        XCTAssertGreaterThan(extended, height)
        // The rows the reader reached stay in view: the page came above them.
        XCTAssertGreaterThan(harness.scrollOffset, 0)
        // Back at the bottom, the page above goes.
        _ = harness.scroll(by: extended, frames: 1)
        harness.settle()
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1)
        XCTAssertLessThan(document.frame.height, extended)
    }

    func testKeepsTheRowsInViewWhileRowsAreAppendedBelowAReaderWhoScrolledUp() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settle()
        _ = harness.scroll(by: -600, frames: 2)
        harness.settle()
        let offset = harness.scrollOffset
        let distance = harness.distanceToBottom
        harness.append(3)
        // The reader did not move, and no row left the top above them: rows leaving would shorten
        // the content above the view by their height.
        XCTAssertEqual(harness.scrollOffset, offset, accuracy: 1)
        XCTAssertGreaterThan(harness.distanceToBottom, distance - Self.rowHeight)
        XCTAssertGreaterThan(harness.distanceToBottom, 0)
    }

    func testBringsASinglePageWhenTheReaderReachesTheTop() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settle()
        let document = try XCTUnwrap(harness.scrollView?.documentView)
        let page = document.frame.height
        _ = harness.scroll(by: -page, frames: 1)
        harness.settle()
        // A page of rows is about as tall as the first one: two would be twice as tall.
        XCTAssertLessThan(document.frame.height - page, page * 1.6)
    }

    func testKeepsTheViewportOnTheRowsThroughALongScroll() throws {
        let harness = ChatHarness(itemCount: 600)
        harness.open()
        harness.settle()
        let scrollView = try XCTUnwrap(harness.scrollView)
        for _ in 0..<240 {
            _ = harness.scroll(by: -80, frames: 1)
            let document = try XCTUnwrap(scrollView.documentView).frame
            let visible = scrollView.contentView.bounds
            // The view never stands past either end of the rows: nothing would be drawn in it.
            XCTAssertGreaterThanOrEqual(visible.minY, document.minY - 1)
            XCTAssertLessThanOrEqual(visible.maxY, document.maxY + scrollView.contentInsets.bottom + 1)
        }
    }

    func testFollowsTheTextStreamedWhileAtTheBottom() throws {
        let harness = ChatHarness(itemCount: 300, streaming: true)
        harness.open()
        harness.settle()
        let document = try XCTUnwrap(harness.scrollView?.documentView)
        let height = document.frame.height
        XCTAssertNotNil(harness.stream(LiveTextScript(tokenCount: 150, codeLines: 20)))
        harness.settle()
        XCTAssertGreaterThan(document.frame.height, height)
        XCTAssertEqual(harness.distanceToBottom, 0, accuracy: 1)
    }
}

extension ChatHarness {
    /// How far the bottom of the conversation is below the bottom of the view.
    var distanceToBottom: CGFloat {
        guard let scrollView, let document = scrollView.documentView else { return 0 }
        return document.frame.height + scrollView.contentInsets.bottom - scrollView.contentView.bounds.maxY
    }
}
