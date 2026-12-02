import AppKit
import DesignSystem
import FeatureTesting
import XCTest

@testable import Chat

/// The conversation under a scroll of the reader that reaches its bottom: no frame moves it further
/// than the gesture asks, nor moves it once the gesture ends, whether rows laid out in the
/// background land meanwhile or the agent writes. Part of make perf-swift-budget.
@MainActor
final class ChatBottomTests: XCTestCase {
    /// How far a frame may move the conversation past what the reader asked, in points: rounding.
    static let tolerance: CGFloat = 0.5

    override func setUpWithError() throws {
        try ChatHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    func testAFlingToTheBottomMovesTheConversationOnlyAsTheReaderAsks() throws {
        let harness = ChatHarness(itemCount: 2_000)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(60))
        // Far up, where the rows near the bottom let go of their layouts, then a fling that ends on
        // the bottom while the rows coming into view are laid out again.
        harness.travelUp()
        _ = harness.scroll(
            by: harness.maxScroll - 4_000 - (harness.scrollView?.contentView.bounds.minY ?? 0), frames: 1)
        let shifts = harness.liveScroll(ChatHarness.fling(from: 320, frames: 150))
        XCTAssertLessThan(harness.controller?.distanceToBottom ?? .infinity, 1, "the fling reached the bottom")
        assertNoJump(shifts, "fling")
        assertStill(harness, "after the fling")
    }

    func testASlowScrollToTheBottomWhileTheAgentWritesMovesTheConversationOnlyAsTheReaderAsks() throws {
        let harness = ChatHarness(itemCount: 2_000, streaming: true)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(60))
        harness.travelUp()
        _ = harness.scroll(by: harness.maxScroll - 300 - (harness.scrollView?.contentView.bounds.minY ?? 0), frames: 1)
        // A few points a frame, as a trackpad moved slowly, through the last screen and past it,
        // while tokens land.
        let tokens = harness.tokens()
        let shifts = harness.liveScroll(Array(repeating: 6, count: 120)) { _ in tokens(3) }
        assertNoJump(shifts, "slow scroll")
    }

    func testAGestureThatStopsNearTheBottomEasesToItsEnd() throws {
        let harness = ChatHarness(itemCount: 2_000)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(60))
        // A gesture that ends short of the bottom, within the distance that follows it: the newest
        // text is brought into view.
        _ = harness.liveScroll(Array(repeating: -3, count: 10))
        let stopped = harness.controller?.distanceToBottom ?? 0
        XCTAssertGreaterThan(stopped, 20)
        harness.settleEase()
        harness.assertReachesTheBottom("eased to the bottom")
        assertStill(harness, "at the bottom")
    }

    func testAKeyPressedWhileTheViewEasesKeepsWhereTheKeyTookIt() throws {
        let harness = ChatHarness(itemCount: 2_000)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(60))
        let document = try XCTUnwrap(harness.document)
        let clip = try XCTUnwrap(harness.scrollView?.contentView)
        let keys: [(String, () -> Void)] = [
            ("Page Up", { document.scrollPageUp(nil) }), ("Up", { document.moveUp(nil) }),
            ("Home", { document.scrollToBeginningOfDocument(nil) }),
        ]
        for (name, press) in keys {
            _ = harness.scroll(by: harness.maxScroll - clip.bounds.minY, frames: 1)
            // A gesture that stops near the bottom starts to ease to it; a key comes meanwhile.
            _ = harness.liveScroll(Array(repeating: -3, count: 10))
            harness.settle(frames: 1)
            press()
            let pressed = clip.bounds.minY
            harness.settleEase()
            XCTAssertEqual(clip.bounds.minY, pressed, accuracy: Self.tolerance, "\(name): the ease undid the key")
            XCTAssertFalse(harness.controller?.isPinned ?? true, "\(name): the reader left the bottom")
        }
    }

    func testFingersRestingAtTheBottomWhileTheAgentWritesKeepFollowingIt() throws {
        let harness = ChatHarness(itemCount: 2_000, streaming: true)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(60))
        let tokens = harness.tokens()
        // Fingers on the trackpad, not moving, while the text grows below the view.
        _ = harness.liveScroll(Array(repeating: 0, count: 60)) { _ in tokens(4) }
        harness.settleEase()
        for _ in 0..<60 {
            tokens(4)
            harness.settle(frames: 1)
        }
        harness.settle(frames: 10)
        XCTAssertTrue(harness.controller?.isPinned ?? false)
        harness.assertReachesTheBottom("the newest text shows")
    }

    func testFingersThatNudgeDownAfterRestingWhileTheAgentWritesKeepFollowingIt() throws {
        let harness = ChatHarness(itemCount: 2_000, streaming: true)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(60))
        harness.placeView(by: -146)
        let tokens = harness.tokens()
        // Fingers resting while a few hundred points of text come below, then a few points down.
        let grown = harness.document?.frame.height ?? 0
        _ = harness.liveScroll(Array(repeating: 0, count: 90) + Array(repeating: 2, count: 5)) { _ in tokens(5) }
        XCTAssertGreaterThan((harness.document?.frame.height ?? 0) - grown, 200, "text came below the view")
        harness.settleEase()
        XCTAssertTrue(harness.controller?.isPinned ?? false, "a move down never lets go of the bottom")
        harness.assertReachesTheBottom("the newest text shows")
    }

    func testTheWheelOfAMouseLetsGoOfTheBottom() throws {
        let harness = ChatHarness(itemCount: 2_000, streaming: true)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(60))
        // A classic mouse: no live scroll around its moves, only the move told after.
        for _ in 0..<20 { _ = harness.scroll(by: -40, frames: 1, legacyWheel: true) }
        let offset = harness.scrollOffset
        XCTAssertFalse(harness.controller?.isPinned ?? true, "the wheel up let go of the bottom")
        XCTAssertNotNil(harness.stream(LiveTextScript(tokenCount: 150)))
        harness.settle()
        XCTAssertEqual(harness.scrollOffset, offset, accuracy: Self.tolerance, "the text written moved the reader")
    }

    func testShortNotchesOfAWheelWhileTheAgentWritesLetGoOfTheBottom() throws {
        let harness = ChatHarness(itemCount: 2_000, streaming: true)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(60))
        let tokens = harness.tokens()
        // Notches no longer than the distance that follows the bottom, a token landing after each.
        for _ in 0..<20 {
            let offset = harness.scrollOffset
            _ = harness.scroll(by: -Size.followDistance, frames: 1, legacyWheel: true)
            XCTAssertFalse(harness.controller?.isPinned ?? true, "a notch up let go of the bottom")
            XCTAssertLessThan(harness.scrollOffset, offset, "the notch moved the reader up")
            tokens(4)
            harness.settle(frames: 2)
        }
        let offset = harness.scrollOffset
        for _ in 0..<30 {
            tokens(4)
            harness.settle(frames: 1)
        }
        XCTAssertEqual(harness.scrollOffset, offset, accuracy: Self.tolerance, "the text written moved the reader")
    }

    func testTheDownKeyWhileTheViewEasesKeepsFollowingTheBottom() throws {
        let harness = ChatHarness(itemCount: 2_000)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(60))
        harness.placeView(by: -146)
        let document = try XCTUnwrap(harness.document)
        // A gesture that stops near the bottom starts to ease to it; the Down key comes meanwhile.
        _ = harness.liveScroll(Array(repeating: -3, count: 10))
        harness.settle(frames: 1)
        document.moveDown(nil)
        harness.settleEase()
        XCTAssertTrue(harness.controller?.isPinned ?? false)
        harness.assertReachesTheBottom()
    }

    func testAScrollToTheBottomWhileTheAgentWritesHoldsTheRowsTheReaderSees() throws {
        let harness = ChatHarness(itemCount: 2_000, streaming: true)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(60))
        harness.travelUp()
        _ = harness.scroll(
            by: harness.maxScroll - 1_600 - (harness.scrollView?.contentView.bounds.minY ?? 0), frames: 1)
        let tokens = harness.tokens()
        // A few tokens each frame, as they come.
        let shifts = harness.liveScroll(ChatHarness.fling(from: 120, frames: 120)) { _ in tokens(3) }
        let rowShifts = shifts.compactMap { shift in shift.rowMoved.map { abs(-$0 - shift.asked) } }
        XCTAssertLessThanOrEqual(rowShifts.max() ?? 0, Self.tolerance, "a row in view moved past the gesture")
    }

    private func assertNoJump(_ shifts: [FrameShift], _ label: String) {
        let worst = shifts.indices.max { shifts[$0].extra < shifts[$1].extra }
        let extra = worst.map { shifts[$0].extra } ?? 0
        print("PERF bottom \(label) frames=\(shifts.count) worst-extra=\(extra) at=\(worst ?? -1)")
        XCTAssertLessThanOrEqual(extra, Self.tolerance, "\(label): a frame jumped")
    }

    /// No frame moves the conversation once the reader let go, whatever lands meanwhile.
    private func assertStill(_ harness: ChatHarness, _ label: String) {
        guard let clip = harness.scrollView?.contentView else { return }
        var origin = clip.bounds.minY
        var worst: CGFloat = 0
        for _ in 0..<90 {
            harness.settle(frames: 1)
            worst = max(worst, abs(clip.bounds.minY - origin))
            origin = clip.bounds.minY
        }
        print("PERF bottom still \(label) worst-move=\(worst)")
        XCTAssertLessThanOrEqual(worst, Self.tolerance, "\(label): the conversation moved on its own")
    }
}

extension ChatHarness {
    /// Checks that the reader follows the bottom and the view reaches it within a bounded time: the
    /// ease and the text written land on the clock, which a busy machine stretches.
    func assertReachesTheBottom(
        _ message: String = "the view reaches the bottom", file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(controller?.isPinned ?? false, "the reader follows the bottom", file: file, line: line)
        runMainLoop { (controller?.distanceToBottom ?? .infinity) < 1 }
        XCTAssertLessThan(controller?.distanceToBottom ?? .infinity, 1, message, file: file, line: line)
    }

    /// Draws frames until the view no longer eases after a gesture: the ease lasts a time, not a
    /// number of frames.
    func settleEase() {
        runMainLoop { controller?.ease == nil }
        settle(frames: 4)
    }

    /// Moves the view as AppKit does when it lays the window out, with no move of the reader nor of
    /// the conversation: the conversation follows the bottom back on its own.
    func placeView(by distance: CGFloat) {
        guard let clip = scrollView?.contentView else { return }
        clip.scroll(to: CGPoint(x: 0, y: clip.bounds.minY + distance))
        scrollView?.reflectScrolledClipView(clip)
        settle(frames: 2)
    }

    /// Pushes the next tokens of an answer on the stream of the last item, a count at each call.
    func tokens(_ script: LiveTextScript = LiveTextScript(tokenCount: 2_000)) -> (Int) -> Void {
        var next = 0
        return { [self] count in
            for _ in 0..<count where next < script.deltas.count {
                let delta = script.deltas[next]
                stream.connection.pushText(
                    delta.text, offset: delta.offset, item: Self.streamingItemID, session: sessionID)
                next += 1
            }
        }
    }

    /// Scrolls up through more rows than the conversation keeps layouts of, a screen at a time, so
    /// that the rows near the bottom let go of theirs.
    func travelUp() {
        for _ in 0..<60 {
            _ = scroll(by: -900, frames: 1)
            settle(frames: 1)
        }
    }
}
