import Darwin
import FeatureTesting
import XCTest

@testable import Chat

/// The chat on the largest sessions an owner keeps, of 20,000 and 76,000 items: what the
/// conversation holds in memory once laid out, what an item that comes costs the main thread, and
/// how it scrolls and follows the text being written. Each budget is about three times what an
/// Apple silicon Mac measures. Built in release: make perf-swift-budget.
@MainActor
final class ChatScaleTests: XCTestCase {
    /// The memory the conversation of the large sessions takes once laid out, past that of the
    /// store, in megabytes: the heights of every row and the layouts of the rows near the view.
    static let memory: [Int: Double] = [20_000: 96, 76_000: 256]
    /// The median work of the main thread for an item that comes, until it is drawn, in
    /// milliseconds: about three times what it takes at each size (10 and 33 ms), the store and the
    /// rows still copying and comparing the items of the session once per item. The best of two
    /// runs: a busy machine slows one, a regression slows both.
    static let appendMedian: [Int: Double] = [20_000: 30, 76_000: 100]
    /// The 95th percentile of a scroll of a large session, in milliseconds.
    static let scrollP95: Double = 8.3
    /// The share of hitches while an answer streams into a large session.
    static let streamHitchRate = 0.05
    /// The work of the main thread to copy the whole of a large session: the budget of a frame,
    /// the rows far from the view read in the background.
    static let copyAll: Duration = .milliseconds(8)

    override func setUpWithError() throws {
        try ChatHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run { ChatHarness.closeAll() }
    }

    func testASessionOf20000ItemsStaysInBudget() throws {
        try measure(itemCount: 20_000)
    }

    func testASessionOf76000ItemsStaysInBudget() throws {
        try measure(itemCount: 76_000)
    }

    func testCopyingAllOfASessionOf20000ItemsStaysInAFrame() throws {
        let harness = ChatHarness(itemCount: 20_000)
        harness.open()
        harness.settleUntilLaidOut(timeout: 120)
        let controller = try XCTUnwrap(harness.controller)
        controller.selectAllText()
        var copied: CopiedText?
        controller.copyText = { copied = $0 }
        let clock = ContinuousClock()
        let start = clock.now
        let work = clock.measure { controller.copySelection() }
        let text = try XCTUnwrap(copied).wait()
        print("PERF scale 20k copy all main=\(work) ready=\(clock.now - start) characters=\(text.utf16.count)")
        XCTAssertLessThanOrEqual(work, Self.copyAll)
        XCTAssertEqual(text, controller.selectedText, "the text read in the background is the selection's")
    }

    private func measure(itemCount: Int) throws {
        let harness = ChatHarness(itemCount: itemCount, streaming: true)
        harness.settle(frames: 2)
        let before = ChatHarness.footprint
        let open = harness.open()
        harness.settleUntilLaidOut(timeout: 120)
        XCTAssertEqual(harness.document?.count, harness.model.rows.count)
        let memory = Double(ChatHarness.footprint - before) / 1_048_576
        let scroll = FrameStats(harness.scroll(by: -60, frames: 300))
        harness.settle(frames: 2)
        XCTAssertTrue(harness.rowsInViewAreDrawn, "the rows scrolled are drawn")
        _ = harness.scroll(by: 1_000_000, frames: 1)
        harness.settle()
        let appends =
            [FrameStats(harness.appendTimed(40)), FrameStats(harness.appendTimed(40))]
            .min { $0.median < $1.median } ?? FrameStats([])
        let stream = FrameStats(try XCTUnwrap(harness.stream(LiveTextScript(tokenCount: 600))))
        let name = "\(itemCount / 1_000)k"
        print(
            String(
                format: "PERF scale %@ rows=%d open=%.0fms memory=%.0fMB layouts=%d", name, harness.model.rows.count,
                open / .milliseconds(1), memory, harness.document?.controller?.cache.count ?? -1))
        print("PERF scale \(name) scroll \(scroll)")
        print("PERF scale \(name) append \(appends)")
        print("PERF scale \(name) stream \(stream)")
        XCTAssertLessThan(memory, try XCTUnwrap(Self.memory[itemCount]))
        XCTAssertLessThan(scroll.p95, Self.scrollP95)
        XCTAssertLessThan(appends.median, try XCTUnwrap(Self.appendMedian[itemCount]))
        XCTAssertLessThanOrEqual(stream.hitchRate, Self.streamHitchRate)
    }
}

extension ChatHarness {
    /// The memory the heap of the process holds, in bytes.
    static var footprint: Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    /// Makes the agent answer count messages, one a frame, each a row appended to the
    /// conversation; returns the work of the main thread for each, until it is drawn.
    func appendTimed(_ count: Int) -> [Duration] {
        let sessionID = sessionID
        return (0..<count).map { index in
            let start = (store.items(for: sessionID, scope: .main) ?? []).count
            return Self.work {
                append(text: "Réponse \(index) : c'est fait.")
                spin { (store.items(for: sessionID, scope: .main) ?? []).count > start }
                RunLoop.main.run(mode: .default, before: .now)
                drawFrame()
            }
        }
    }
}
