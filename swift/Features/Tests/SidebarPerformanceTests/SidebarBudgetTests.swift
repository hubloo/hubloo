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
    /// The 95th percentile of the work of a frame while typing in the search.
    static let typeP95: Double = 10

    override func setUpWithError() throws {
        try SidebarHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run { SidebarHarness.closeAll() }
    }

    /// bestOf measures again once when the first run misses the budget: a busy machine slows one run,
    /// a regression slows them both.
    private func bestOf(_ measure: () -> FrameStats, within budget: (FrameStats) -> Bool) -> FrameStats {
        let first = measure()
        guard !budget(first) else { return first }
        SidebarHarness.closeAll()
        let second = measure()
        return second.hitchRate < first.hitchRate ? second : first
    }

    func testScrollingInProgressStaysInBudget() {
        let stats = bestOf {
            SidebarPerformanceTests.scroll(Self.sessionCount, mode: .inProgress)
        } within: {
            $0.p95 < Self.scrollP95 && $0.hitchRate <= Self.scrollHitchRate
        }
        print("PERF budget sidebar scroll \(stats)")
        XCTAssertGreaterThan(stats.count, 100, "the list scrolls")
        XCTAssertLessThan(stats.p95, Self.scrollP95)
        XCTAssertLessThanOrEqual(stats.hitchRate, Self.scrollHitchRate)
    }

    func testScrollingRecentsWhileSessionsWorkStaysInBudget() {
        let stats = bestOf {
            SidebarPerformanceTests.scroll(
                Self.sessionCount, mode: .recents, working: SidebarPerformanceTests.workingCount,
                liveEvery: SidebarHarness.framesPerLiveUpdate)
        } within: {
            $0.p95 < Self.liveP95 && $0.hitchRate <= Self.liveHitchRate
        }
        print("PERF budget sidebar scroll recents live \(stats)")
        XCTAssertGreaterThan(stats.count, 100, "the list scrolls")
        XCTAssertLessThan(stats.p95, Self.liveP95)
        XCTAssertLessThanOrEqual(stats.hitchRate, Self.liveHitchRate)
    }

    func testTypingAndScrollingTheSearchStaysInBudget() throws {
        let typing = try SidebarPerformanceTests.typeInSearch(Self.sessionCount)
        print("PERF budget sidebar type search \(typing)")
        XCTAssertLessThan(typing.p95, Self.typeP95)
        SidebarHarness.closeAll()
        let scrolling = try SidebarPerformanceTests.scrollSearchResults(Self.sessionCount)
        print("PERF budget sidebar scroll search \(scrolling)")
        XCTAssertGreaterThan(scrolling.count, 20, "the hits scroll")
        XCTAssertLessThan(scrolling.p95, Self.scrollP95)
    }
}
