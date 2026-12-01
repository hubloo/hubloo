import FeatureTesting
import XCTest

/// The budgets of the chats of a group shown side by side (make perf-swift-budget): two and three
/// conversations of 2,000 items, every agent writing an answer at the pace of a model, while the
/// reader watches or scrolls one of them. Each chat lays out and draws its own rows, so the frames of
/// the group stay within the budget of a 120 Hz display however many write at once.
@MainActor
final class GroupBudgetTests: XCTestCase {
    /// The 95th percentile of the work of a frame while every agent of the group writes, in
    /// milliseconds: the budget of a frame.
    static let streamP95: Double = 8.3
    /// The share of hitches while every agent of the group writes.
    static let streamHitchRate = 0.05
    /// The 95th percentile of the work of a frame while the reader scrolls a chat as the others
    /// write, in milliseconds: the budget of a frame.
    static let scrollP95: Double = 8.3
    /// The 99th percentile of the same scroll, in milliseconds.
    static let scrollP99: Double = 12

    override func setUpWithError() throws {
        try ChatHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run { GroupHarness.closeAll() }
    }

    func testTwoChatsWritingSideBySideStayInBudget() throws {
        let best = try bestOfTwo(within: Self.streamBudget) {
            try XCTUnwrap(GroupHarness(chats: 2).opened().stream(Self.answer))
        }
        print("PERF budget group of 2 streaming \(best)")
        XCTAssertLessThan(best.p95, Self.streamP95)
        XCTAssertLessThanOrEqual(best.hitchRate, Self.streamHitchRate)
    }

    func testThreeChatsWritingSideBySideStayInBudget() throws {
        let best = try bestOfTwo(within: Self.streamBudget) {
            try XCTUnwrap(GroupHarness(chats: 3).opened().stream(Self.answer))
        }
        print("PERF budget group of 3 streaming \(best)")
        XCTAssertLessThan(best.p95, Self.streamP95)
        XCTAssertLessThanOrEqual(best.hitchRate, Self.streamHitchRate)
    }

    func testScrollingAChatBesideTwoWritingStaysInBudget() throws {
        let best = try bestOfTwo(within: FrameBudget(p95: Self.scrollP95, p99: Self.scrollP99)) {
            let harness = GroupHarness(chats: 3).opened()
            XCTAssertEqual(harness.scrollViews.count, 3, "the three conversations show")
            let start = harness.scrollOffset(of: 0)
            let durations = try XCTUnwrap(harness.stream(Self.answer, scrolling: 0))
            XCTAssertLessThan(harness.scrollOffset(of: 0), start, "the reader scrolled up")
            return durations
        }
        print("PERF budget group of 3 scroll beside streaming \(best)")
        XCTAssertLessThan(best.p95, Self.scrollP95)
        XCTAssertLessThan(best.p99, Self.scrollP99)
    }

    /// The answer each agent writes: prose, a list, a table and a block of code, some twenty seconds
    /// at the pace of a model.
    static let answer = LiveTextScript(tokenCount: 300)

    /// The budget of the frames while every agent of the group writes.
    static var streamBudget: FrameBudget {
        FrameBudget(p95: streamP95, hitchRate: streamHitchRate)
    }

    /// The best of two runs (bestRun), the windows of the first closed before the second.
    private func bestOfTwo(within budget: FrameBudget, _ measure: () throws -> [Duration]) throws -> FrameStats {
        try bestRun(of: 2, within: budget, between: GroupHarness.closeAll) { FrameStats(try measure()) }
    }
}

extension GroupHarness {
    /// opened opens the harness and returns it.
    fileprivate func opened() -> GroupHarness {
        open()
        return self
    }
}
