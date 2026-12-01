import FeatureCore
import FeatureTesting
import XCTest

/// The budgets of the main window of a heavy user, 9,000 sessions held and twenty agents at work
/// (make perf-swift-budget). The views that frame the sessions are drawn again only for a change of
/// what they show: the events of a session in the background draw none of them, those of the
/// session open draw the composer and the window a few times a second at most; a store observed as
/// a whole draws each of them about six times a second whatever session changes. The work of the
/// main thread is held to about three times what an Apple silicon Mac measures.
@MainActor
final class WindowBudgetTests: XCTestCase {
    /// The work of the main thread per second at rest, in milliseconds.
    static let idleWork: Double = 60
    /// The work of the main thread per second while twenty agents work in the background.
    static let streamingWork: Double = 150
    /// The work of the main thread per second while the session open is one of them.
    static let openStreamingWork: Double = 500
    /// The bodies of each view per second while the agents work in the background.
    static let backgroundBodies: Double = 0.5
    /// The bodies of the window, the sidebar and the inspector per second while the session open
    /// works: its session changes every three seconds.
    static let openFrameBodies: Double = 2
    /// The bodies of the composer per second while the session open works: its activity changes
    /// every second, its text never draws it.
    static let openComposerBodies: Double = 4

    override func setUpWithError() throws {
        try WindowHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run { WindowHarness.closeAll() }
    }

    /// bestOf measures again once when the first run misses the budget of its work, and keeps the
    /// run closest to it (bestRun): a busy machine slows one run, a regression slows them both. The
    /// bodies counted do not depend on the machine.
    private func bestOf(_ measure: () -> WindowStats, within work: Double) -> WindowStats {
        bestRun(of: 2, within: WindowWork(perSecond: work), measure)
    }

    /// WindowWork bounds the work of the main thread per second of a measure of the window.
    private struct WindowWork: RunBudget {
        let perSecond: Double

        func holds(_ stats: WindowStats) -> Bool {
            stats.workPerSecond < perSecond
        }

        func overrun(_ stats: WindowStats) -> Double {
            stats.workPerSecond / perSecond
        }
    }

    func testTheWindowAtRestStaysInBudget() {
        let stats = bestOf({ WindowPerformanceTests.measure(streaming: false) }, within: Self.idleWork)
        print("PERF budget window idle \(stats)")
        XCTAssertLessThan(stats.workPerSecond, Self.idleWork)
        for view in BodyCount.Counted.allCases {
            XCTAssertLessThanOrEqual(stats.bodiesPerSecond(view), Self.backgroundBodies, "\(view)")
        }
    }

    func testAgentsInTheBackgroundDrawNoneOfTheWindow() {
        let stats = bestOf({ WindowPerformanceTests.measure(streaming: true) }, within: Self.streamingWork)
        print("PERF budget window streaming elsewhere \(stats)")
        XCTAssertGreaterThan(stats.events, 1_000, "the agents stream")
        XCTAssertLessThan(stats.workPerSecond, Self.streamingWork)
        for view in BodyCount.Counted.allCases {
            XCTAssertLessThanOrEqual(stats.bodiesPerSecond(view), Self.backgroundBodies, "\(view)")
        }
    }

    func testTheSessionOpenStreamingDrawsOnlyWhatChanges() {
        let stats = bestOf(
            { WindowPerformanceTests.measure(streaming: true, openWorking: true) }, within: Self.openStreamingWork)
        print("PERF budget window streaming open session \(stats)")
        XCTAssertLessThan(stats.workPerSecond, Self.openStreamingWork)
        for view in [BodyCount.Counted.window, .sidebar, .inspector] {
            XCTAssertLessThanOrEqual(stats.bodiesPerSecond(view), Self.openFrameBodies, "\(view)")
        }
        XCTAssertLessThanOrEqual(stats.bodiesPerSecond(.composer), Self.openComposerBodies)
    }
}
