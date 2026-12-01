import DesignSystem
import FeatureTesting
import XCTest

/// The budgets of the lists of the sidebar, on the heavy user of 3,000 sessions listed among 8,849
/// (make perf-swift-budget). The 95th percentiles are about three times what an Apple silicon Mac
/// measures, so a slower or busy runner passes; the hitch rates are about three times what a busy
/// Mac measures. A SwiftUI List, which makes every row it brings in, misses them: past 10 % of
/// hitches while scrolling, past 20 % and a 95th percentile of 40 ms while sessions change.
@MainActor
final class SidebarBudgetTests: XCTestCase {
    static let sessionCount = 3_000
    /// The 95th percentile of the work of a frame while scrolling a list, in milliseconds.
    static let scrollP95: Double = 12
    /// The share of hitches, frames over 8.3 ms, while scrolling a list.
    static let scrollHitchRate = 0.04
    /// The 95th percentile while a session changes every 100 ms during the scroll.
    static let liveP95: Double = 12
    /// The share of hitches while a session changes every 100 ms during the scroll.
    static let liveHitchRate = 0.08
    /// The 95th percentile of the work of a frame while typing in the search, in milliseconds: a key
    /// draws the field alone, which a key that lays out the sidebar again overshoots.
    static let typeP95: Double = 5

    override func setUpWithError() throws {
        try SidebarHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run { SidebarHarness.closeAll() }
    }

    /// The runs of a measure, at most: the first that holds its budget ends them.
    static let attempts = 3
    /// The rest between two runs, so the second does not land in the same burst of the machine.
    static let restBetweenRuns: TimeInterval = 5

    /// bestOf measures until a run holds the budget, at most `attempts` times, resting between runs,
    /// and keeps the run that holds it, or else the closest one (bestRun). The work of a frame is
    /// the time the main thread works, and a machine whose other processes load its memory and
    /// caches, as a build beside the tests does for a minute or two, stretches every frame alike:
    /// these frames, about a third of the budget of a frame on a machine at rest, then cross it by
    /// the tens of percent. A run right after one that missed lands in the same burst, one a few
    /// seconds later often does not; a regression slows every run.
    private func bestOf(within budget: FrameBudget, _ measure: () throws -> FrameStats) rethrows -> FrameStats {
        try bestRun(
            of: Self.attempts, within: budget,
            between: {
                SidebarHarness.closeAll()
                SidebarHarness.rest(for: Self.restBetweenRuns)
            }, measure)
    }

    func testScrollingInProgressStaysInBudget() {
        let stats = bestOf(within: FrameBudget(p95: Self.scrollP95, hitchRate: Self.scrollHitchRate)) {
            SidebarPerformanceTests.scroll(Self.sessionCount, mode: .inProgress)
        }
        print("PERF budget sidebar scroll \(stats)")
        XCTAssertGreaterThan(stats.count, 100, "the list scrolls")
        XCTAssertLessThan(stats.p95, Self.scrollP95)
        XCTAssertLessThanOrEqual(stats.hitchRate, Self.scrollHitchRate)
    }

    func testScrollingRecentsWhileSessionsWorkStaysInBudget() {
        let stats = bestOf(within: FrameBudget(p95: Self.liveP95, hitchRate: Self.liveHitchRate)) {
            SidebarPerformanceTests.scroll(
                Self.sessionCount, mode: .recents, working: SidebarPerformanceTests.workingCount,
                liveEvery: SidebarHarness.framesPerLiveUpdate)
        }
        print("PERF budget sidebar scroll recents live \(stats)")
        XCTAssertGreaterThan(stats.count, 100, "the list scrolls")
        XCTAssertLessThan(stats.p95, Self.liveP95)
        XCTAssertLessThanOrEqual(stats.hitchRate, Self.liveHitchRate)
    }

    func testTypingAndScrollingTheSearchStaysInBudget() throws {
        // A key in eight frames: the 95th percentile of the frames of the typing is that of the
        // keys, the frames between them costing a tenth of a millisecond.
        let typing = try bestOf(within: FrameBudget(p95: Self.typeP95)) {
            try SidebarPerformanceTests.typeInSearch(Self.sessionCount)
        }
        print("PERF budget sidebar type search \(typing)")
        XCTAssertLessThan(typing.p95, Self.typeP95)
        SidebarHarness.closeAll()
        let scrolling = try bestOf(within: FrameBudget(p95: Self.scrollP95)) {
            try SidebarPerformanceTests.scrollSearchResults(Self.sessionCount)
        }
        print("PERF budget sidebar scroll search \(scrolling)")
        XCTAssertGreaterThan(scrolling.count, 20, "the hits scroll")
        XCTAssertLessThan(scrolling.p95, Self.scrollP95)
    }
}
