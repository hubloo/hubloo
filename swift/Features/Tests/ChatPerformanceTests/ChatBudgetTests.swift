import FeatureTesting
import XCTest

/// The budgets of the chat, on the few measurements that catch a regression in little time (make
/// perf-swift-budget). Each budget is about three times what an Apple silicon Mac measures, so that
/// a slower shared runner passes while a lost optimization, which costs ten times more, fails.
@MainActor
final class ChatBudgetTests: XCTestCase {
    /// The work of the main thread to open the long session and show its last rows.
    static let openLong: Duration = .milliseconds(450)
    /// The share of hitches, frames over 8.3 ms, while an answer streams into the long session.
    static let streamHitchRate = 0.05
    /// The share of hitches while typing in the composer over a short session: a key costs a few
    /// milliseconds, close to the budget of a frame on a slow runner, so only a regression that
    /// makes most keys miss fails.
    static let typeHitchRate = 0.5
    /// The 95th percentile of the work of a frame while typing, in milliseconds.
    static let typeP95: Double = 25
    /// The 95th percentile of the work of a frame while typing or moving the caret in a draft of
    /// 500 lines, in milliseconds: the budget of a frame, which a text laid out whole on each key
    /// overshoots a hundred times.
    static let longDraftP95: Double = 8.3
    /// The 95th percentile of the work of a frame while scrolling the long session, in
    /// milliseconds: the budget of a frame at 120 Hz, about three times what a scroll costs.
    static let scrollP95: Double = 8.3
    /// The 99th percentile of a scroll, in milliseconds.
    static let scrollP99: Double = 12
    /// The share of hitches while scrolling the long session.
    static let scrollHitchRate = 0.02
    /// The 95th percentile of the work of a frame while the window of the long session resizes,
    /// in milliseconds: the budget of a frame, which laying out and drawing the rows in view of a
    /// wide window on each frame overshoots.
    static let resizeP95: Double = 8.3
    /// The share of hitches while the window resizes.
    static let resizeHitchRate = 0.05

    override func setUpWithError() throws {
        try ChatHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    func testOpeningTheLongSessionStaysInBudget() {
        let work = openLong { ChatHarness() }
        print("PERF budget open long \(work / .milliseconds(1))ms")
        XCTAssertLessThan(work, Self.openLong)
    }

    func testStreamingIntoTheLongSessionStaysInBudget() throws {
        let harness = ChatHarness(streaming: true)
        harness.open()
        harness.settle()
        let stats = FrameStats(try XCTUnwrap(harness.stream(LiveTextScript(tokenCount: 600))))
        print("PERF budget stream long \(stats)")
        XCTAssertLessThanOrEqual(stats.hitchRate, Self.streamHitchRate)
    }

    func testScrollingTheLongSessionStaysInBudget() {
        let best = scrollLong { ChatHarness() }
        print("PERF budget scroll long \(best)")
        assertScrollInBudget(best)
    }

    func testScrollingALongSessionOfImagesStaysInBudget() {
        // One message of the user in three carries one to three images: their thumbnails are
        // decoded as their rows are laid out, ahead of the scroll.
        let best = scrollLong { ChatHarness(imageEvery: 3) }
        print("PERF budget scroll images \(best)")
        assertScrollInBudget(best)
    }

    func testOpeningALongSessionOfImagesStaysInBudget() {
        let work = openLong { ChatHarness(imageEvery: 3) }
        print("PERF budget open images \(work / .milliseconds(1))ms")
        XCTAssertLessThan(work, Self.openLong)
    }

    /// The work of the opening of a long session, the best of three (bestRun).
    private func openLong(_ make: () -> ChatHarness) -> Duration {
        bestRun(of: 3, within: WorkBudget(Self.openLong)) { make().open() }
    }

    /// The budget of a scroll of the long session.
    private static var scrollBudget: FrameBudget {
        FrameBudget(p95: scrollP95, p99: scrollP99, hitchRate: scrollHitchRate)
    }

    /// A scroll of a long session up, each run drawing the rows it scrolled to, the best of three
    /// (bestRun).
    private func scrollLong(_ make: () -> ChatHarness) -> FrameStats {
        bestRun(of: 3, within: Self.scrollBudget) {
            let harness = make()
            harness.open()
            harness.settleUntilLaidOut()
            let stats = FrameStats(harness.scroll(by: -60, frames: 300))
            harness.settle(frames: 2)
            XCTAssertTrue(harness.rowsInViewAreDrawn, "the rows scrolled are drawn")
            harness.close()
            return stats
        }
    }

    private func assertScrollInBudget(_ stats: FrameStats, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan(stats.p95, Self.scrollP95, file: file, line: line)
        XCTAssertLessThan(stats.p99, Self.scrollP99, file: file, line: line)
        XCTAssertLessThanOrEqual(stats.hitchRate, Self.scrollHitchRate, file: file, line: line)
    }

    func testResizingTheLongSessionStaysInBudget() {
        // The best of three runs (bestRun), in the wide window of a large display, where the
        // conversation runs the whole width of the card.
        let best = bestRun(of: 3, within: FrameBudget(p95: Self.resizeP95, hitchRate: Self.resizeHitchRate)) {
            let harness = ChatHarness()
            harness.open(size: ChatHarness.wideWindow)
            harness.settle()
            let stats = FrameStats(harness.resize(frames: 160))
            harness.settle()
            XCTAssertTrue(harness.rowsInViewAreDrawn, "the rows resized are drawn")
            harness.close()
            return stats
        }
        print("PERF budget resize wide long \(best)")
        XCTAssertLessThan(best.p95, Self.resizeP95)
        XCTAssertLessThanOrEqual(best.hitchRate, Self.resizeHitchRate)
    }

    func testTypingOverAShortSessionStaysInBudget() throws {
        // The best of three runs (bestRun).
        let best = try bestRun(of: 3, within: FrameBudget(p95: Self.typeP95, hitchRate: Self.typeHitchRate)) {
            let harness = ChatHarness(itemCount: 30, endsWithLongAnswer: true)
            harness.open()
            harness.settle()
            return FrameStats(try XCTUnwrap(harness.type(ChatHarness.typedMessage)))
        }
        print("PERF budget type short \(best)")
        XCTAssertLessThanOrEqual(best.hitchRate, Self.typeHitchRate)
        XCTAssertLessThan(best.p95, Self.typeP95)
    }

    func testTypingInALongDraftStaysInBudget() throws {
        let best = try bestOfThree { harness in harness.type(ChatHarness.typedMessage) }
        print("PERF budget type long draft \(best)")
        XCTAssertLessThan(best.p95, Self.longDraftP95)
    }

    func testMovingTheCaretInALongDraftStaysInBudget() throws {
        let best = try bestOfThree { harness in harness.press(ChatHarness.caretMoves()) }
        print("PERF budget caret long draft \(best)")
        XCTAssertLessThan(best.p95, Self.longDraftP95)
    }

    /// The best of three runs (bestRun), each over a short session whose composer holds a draft
    /// of 500 lines, the caret in its middle.
    private func bestOfThree(_ measure: (ChatHarness) -> [Duration]?) throws -> FrameStats {
        try bestRun(of: 3, within: FrameBudget(p95: Self.longDraftP95)) {
            let harness = ChatHarness(itemCount: 30, endsWithLongAnswer: true)
            harness.open()
            harness.fill(ChatHarness.longDraft())
            let stats = FrameStats(try XCTUnwrap(measure(harness)))
            harness.close()
            return stats
        }
    }
}
