import DesignSystem
import FeatureCore
import FeatureTesting
import XCTest

/// SidebarPerformanceTests measure the lists of the sidebar of a heavy user, at 300, 1,000 and 3,000
/// sessions: each scenario prints a PERF line, its frames summed up (make perf-swift
/// PERF_FILTER=SidebarPerformanceTests). SidebarBudgetTests hold the heaviest to their budgets.
@MainActor
final class SidebarPerformanceTests: XCTestCase {
    static let sessionCounts = [300, 1_000, 3_000]
    /// The sessions whose agent works, their spinners turning, in the scenarios that have some.
    static let workingCount = 20
    /// What the user types in the search field.
    static let typedQuery = "middleware auth"

    override func setUpWithError() throws {
        try SidebarHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run { SidebarHarness.closeAll() }
    }

    func testOpenTheSidebar() {
        for count in Self.sessionCounts {
            let work = SidebarHarness(sessionCount: count).open()
            print("PERF sidebar open \(count) \(work / .milliseconds(1))ms")
        }
    }

    func testScrollInProgress() {
        for count in Self.sessionCounts {
            print("PERF sidebar scroll in progress \(count) \(Self.scroll(count, mode: .inProgress))")
        }
    }

    func testScrollRecents() {
        for count in Self.sessionCounts {
            print("PERF sidebar scroll recents \(count) \(Self.scroll(count, mode: .recents))")
        }
    }

    func testScrollProjects() {
        for count in Self.sessionCounts {
            print("PERF sidebar scroll projects \(count) \(Self.scroll(count, mode: .projects))")
        }
    }

    func testScrollWithLiveUpdates() {
        for count in Self.sessionCounts {
            let stats = Self.scroll(count, mode: .inProgress, liveEvery: SidebarHarness.framesPerLiveUpdate)
            print("PERF sidebar scroll live \(count) \(stats)")
        }
    }

    func testScrollRecentsWithLiveUpdates() {
        for count in Self.sessionCounts {
            let stats = Self.scroll(count, mode: .recents, liveEvery: SidebarHarness.framesPerLiveUpdate)
            print("PERF sidebar scroll recents live \(count) \(stats)")
        }
    }

    func testScrollWithWorkingSessions() {
        for count in Self.sessionCounts {
            let stats = Self.scroll(
                count, mode: .inProgress, working: Self.workingCount, liveEvery: SidebarHarness.framesPerLiveUpdate)
            print("PERF sidebar scroll working live \(count) \(stats)")
        }
    }

    func testTypeInSearch() throws {
        for count in Self.sessionCounts {
            print("PERF sidebar type search \(count) \(try Self.typeInSearch(count))")
        }
    }

    func testScrollSearchResults() throws {
        for count in Self.sessionCounts {
            print("PERF sidebar scroll search \(count) \(try Self.scrollSearchResults(count))")
        }
    }

    /// scroll opens the sidebar of count sessions, working of them working, in mode and scrolls its
    /// list top to bottom.
    static func scroll(_ count: Int, mode: SidebarMode, working: Int = 0, liveEvery: Int? = nil) -> FrameStats {
        let harness = SidebarHarness(sessionCount: count, workingCount: working, mode: mode)
        harness.open()
        harness.settle()
        return FrameStats(harness.scrollToBottom(liveEvery: liveEvery))
    }

    /// typeInSearch types typedQuery in the search of count sessions.
    static func typeInSearch(_ count: Int) throws -> FrameStats {
        let harness = SidebarHarness(sessionCount: count, mode: .search)
        harness.open()
        harness.settle()
        return FrameStats(try XCTUnwrap(harness.type(typedQuery)))
    }

    /// scrollSearchResults searches count sessions, every machine answering through the store, and
    /// scrolls the hits top to bottom.
    static func scrollSearchResults(_ count: Int) throws -> FrameStats {
        let harness = SidebarHarness(sessionCount: count, mode: .search)
        harness.open()
        harness.settle()
        _ = try XCTUnwrap(harness.type("api"))
        // The hits land after the pause of the search, and show once drawn.
        for _ in 0..<200 where harness.contentHeight < 2_000 {
            harness.settle(frames: 3)
        }
        XCTAssertGreaterThan(harness.contentHeight, 2_000, "the hits show")
        return FrameStats(harness.scrollToBottom())
    }
}
