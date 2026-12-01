import DesignSystem
import FeatureCore
import FeatureTesting
import XCTest

/// WindowPerformanceTests measure the main window of a heavy user, 9,000 sessions held, while
/// twenty agents work and while they rest: the work of the main thread per second and the bodies
/// of the window, the sidebar, the inspector and the composer evaluated per second. Each prints a
/// `PERF` line (make perf-swift PERF_FILTER=WindowPerformanceTests).
@MainActor
final class WindowPerformanceTests: XCTestCase {
    /// The seconds each scenario measures.
    static let seconds = 3

    override func setUpWithError() throws {
        try WindowHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run {
            WindowHarness.closeAll()
            Zoom.apply(.actualSize)
        }
    }

    func testIdle() {
        let stats = Self.measure(streaming: false)
        print("PERF window idle \(stats)")
    }

    func testStreamingElsewhere() {
        let stats = Self.measure(streaming: true)
        print("PERF window streaming elsewhere \(stats)")
    }

    func testStreamingIntoTheOpenSession() {
        let stats = Self.measure(streaming: true, openWorking: true)
        print("PERF window streaming open session \(stats)")
    }

    func testZoom() {
        let harness = WindowHarness()
        harness.open()
        var changes: [Duration] = []
        var after: [Duration] = []
        for zoom in [Zoom(percent: 110), Zoom(percent: 120), .actualSize, Zoom(percent: 90), .actualSize] {
            let frames = harness.zoom(to: zoom, framesAfter: 60)
            changes.append(frames[0])
            after += frames.dropFirst()
        }
        print("PERF window zoom change \(FrameStats(changes))")
        print("PERF window zoom after \(FrameStats(after))")
    }

    /// measure opens the window on a session at rest, or on one that works, lets it settle, then
    /// measures it.
    static func measure(streaming: Bool, openWorking: Bool = false, seconds: Int = seconds) -> WindowStats {
        let harness = WindowHarness(openWorking: openWorking)
        harness.open()
        if streaming { _ = harness.measure(seconds: 1, streaming: true) }
        harness.settle(frames: 30)
        return harness.measure(seconds: seconds, streaming: streaming)
    }
}
