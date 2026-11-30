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

    override func setUpWithError() throws {
        try ChatHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    func testOpeningTheLongSessionStaysInBudget() {
        let work = (0..<3).map { _ in ChatHarness().open() }.min() ?? .zero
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

    func testTypingOverAShortSessionStaysInBudget() throws {
        // The best of three runs: a busy machine slows one run, a regression slows them all.
        var runs: [FrameStats] = []
        for _ in 0..<3 {
            let harness = ChatHarness(itemCount: 30, endsWithLongAnswer: true)
            harness.open()
            harness.settle()
            runs.append(FrameStats(try XCTUnwrap(harness.type(ChatHarness.typedMessage))))
        }
        let best = try XCTUnwrap(runs.min { $0.p95 < $1.p95 })
        print("PERF budget type short \(best)")
        XCTAssertLessThanOrEqual(best.hitchRate, Self.typeHitchRate)
        XCTAssertLessThan(best.p95, Self.typeP95)
    }
}
