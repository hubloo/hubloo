import Darwin
import DesignSystem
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
    /// milliseconds: about half a millisecond at either size, the rows built again from the items
    /// that changed alone, sharing the others with the rows before, and compared from the first
    /// that changed. The budget leaves room for a busy machine, and for the frame of a message
    /// leaving the queue, about twice that of an item. The best of two runs: a busy machine slows
    /// one, a regression slows both.
    static let appendMedian: [Int: Double] = [20_000: 2, 76_000: 3]
    /// The 95th percentile of a scroll of a large session, in milliseconds.
    static let scrollP95: Double = 8.3
    /// The share of hitches while an answer streams into a large session.
    static let streamHitchRate = 0.05
    /// The most frames of a fling of 150 that show a row in view still empty. The main thread
    /// keeps each frame of the fling to its budget, drawing no band but those in view without an
    /// image, so the background has no more than a frame's budget to lay out the rows ahead. The
    /// best of three flings: a busy machine starves the background of one, a regression all three.
    static let flingEmptyFrames = 6
    /// The work of the main thread to copy the whole of a large session: the budget of a frame,
    /// the rows far from the view read in the background.
    static let copyAll: Duration = .milliseconds(8)
    /// The work of the main thread for the frame that takes a new zoom, in milliseconds: the rows in
    /// view laid out again on the spot, the others left to the background.
    static let zoomChange: Double = 60
    /// The share of hitches among the frames after a zoom, while the background lays out every row
    /// of a large session again and hands it over, the reader kept on their row.
    static let zoomHitchRate = 0.1

    override func setUpWithError() throws {
        try ChatHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run {
            ChatHarness.closeAll()
            Zoom.apply(.actualSize)
        }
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
        harness.settleUntilLaidOut(timeout: .seconds(120))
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

    func testZoomingASessionOf20000ItemsStaysInBudget() throws {
        let harness = ChatHarness(itemCount: 20_000)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(120))
        _ = harness.scroll(by: -20_000, frames: 1)
        harness.settle()
        let document = try XCTUnwrap(harness.document)
        let id = document.ids[try XCTUnwrap(document.index(at: harness.scrollOffset))]
        var changes: [Duration] = []
        var after: [Duration] = []
        var relayouts: [Duration] = []
        for zoom in [Zoom(percent: 110), .actualSize] {
            let start = ContinuousClock.now
            let frames = harness.zoom(to: zoom, framesAfter: 120)
            changes.append(frames[0])
            after += frames.dropFirst()
            XCTAssertTrue(harness.settleUntilBackgroundRests())
            relayouts.append(ContinuousClock.now - start)
            XCTAssertEqual(document.ids[try XCTUnwrap(document.index(at: harness.scrollOffset))], id)
        }
        let change = FrameStats(changes)
        let following = FrameStats(after)
        print("PERF scale 20k zoom change \(change)")
        print("PERF scale 20k zoom after \(following)")
        print("PERF scale 20k zoom every row laid out again in \(relayouts.map { $0 / .milliseconds(1) }) ms")
        XCTAssertLessThan(change.worst, Self.zoomChange)
        XCTAssertLessThanOrEqual(following.hitchRate, Self.zoomHitchRate)
    }

    func testAFlingThroughALargeSessionShowsAlmostNoRowEmpty() throws {
        // A fling within the bound needs no other.
        var fewest = Int.max
        for _ in 0..<3 where fewest > Self.flingEmptyFrames {
            fewest = min(fewest, emptyFramesOfAFling())
        }
        XCTAssertLessThanOrEqual(fewest, Self.flingEmptyFrames)
    }

    /// The frames of a fling through a large session that show a row in view still empty.
    private func emptyFramesOfAFling() -> Int {
        // Right after it opens, while the background still lays out the rows above, a fling of
        // 900 points a frame: the rows ahead of it are laid out before they come into view, but in
        // a frame or two of the hundred and fifty, as the threads of the machine allow.
        let harness = ChatHarness(itemCount: 20_000)
        harness.open()
        harness.settle(frames: 5)
        var emptyFrames = 0
        var frames: [Duration] = []
        for _ in 0..<150 {
            frames += harness.scroll(by: -900, frames: 1)
            if harness.emptyRowsInView > 0 { emptyFrames += 1 }
        }
        print("PERF scale 20k fling empty-frames=\(emptyFrames)/150 \(FrameStats(frames))")
        harness.close()
        return emptyFrames
    }

    func testAMessageWaitingInASessionOf76000ItemsStaysInBudget() throws {
        // The agent of the largest session answers around a message waiting in its queue, then
        // takes it: an item that comes costs what it costs without the message, and the message
        // leaving the queue builds again only what came after it, never the whole conversation.
        let harness = ChatHarness(itemCount: 76_000, streaming: true)
        harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(120))
        _ = harness.scroll(by: 1_000_000, frames: 1)
        harness.settle()
        let queued = harness.queue("stop, stop everything")
        runMainLoop { harness.model.composer.queuedMessages.count == 1 }
        harness.settle()
        XCTAssertTrue(harness.model.rows.last?.id.hasPrefix("queued:") == true)

        let appends =
            [FrameStats(harness.appendTimed(40)), FrameStats(harness.appendTimed(40))]
            .min { $0.median < $1.median } ?? FrameStats([])
        let taken = FrameStats([harness.take(queued, text: "stop, stop everything")])
        print("PERF scale 76k queued append \(appends)")
        print("PERF scale 76k queued taken \(taken)")

        XCTAssertTrue(harness.model.composer.queuedMessages.isEmpty)
        XCTAssertLessThan(appends.median, try XCTUnwrap(Self.appendMedian[76_000]))
        XCTAssertLessThan(taken.worst, try XCTUnwrap(Self.appendMedian[76_000]))
    }

    private func measure(itemCount: Int) throws {
        let harness = ChatHarness(itemCount: itemCount, streaming: true)
        harness.settle(frames: 2)
        let before = ChatHarness.footprint
        let open = harness.open()
        harness.settleUntilLaidOut(timeout: .seconds(120))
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
    /// The rows in view that show nothing yet: without a layout, or not drawn where they show.
    var emptyRowsInView: Int {
        guard let document, let controller, let visible = scrollView?.contentView.bounds else { return 0 }
        return document.indices(in: visible).filter { index in
            guard let canvas = document.canvas(at: index) else { return true }
            if canvas.rowLayout.items.isEmpty { return controller.layout(of: document.ids[index]) == nil }
            let inView = visible.intersection(canvas.frame).offsetBy(dx: -canvas.frame.minX, dy: -canvas.frame.minY)
            return !canvas.isDrawn(in: inView)
        }.count
    }

    /// The memory the heap of the process holds, in bytes.
    static var footprint: Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    /// Sends a message the agent leaves in its queue, its item pushed on the stream; returns that
    /// item.
    func queue(_ text: String) -> QueuedItem {
        let id = "itm_queued_\(appended + 1)"
        let position = push {
            $0.id = id
            $0.userMessage = .with {
                $0.clientMessageID = "msg_queued"
                $0.text = text
                $0.queued = true
            }
        }
        return QueuedItem(id: id, clientMessageID: "msg_queued", position: position)
    }

    /// QueuedItem is the item of a message waiting in the queue of the agent.
    struct QueuedItem {
        let id: String
        let clientMessageID: String
        let position: Int64
    }

    /// Has the agent take a message of its queue, as the service tells it: the item waiting is
    /// withdrawn for a new one after what the agent wrote. Returns the work of the main thread
    /// until it is drawn.
    func take(_ queued: QueuedItem, text: String) -> Duration {
        Self.work {
            push {
                $0.id = queued.id
                $0.position = queued.position
            }
            push {
                $0.id = "itm_taken"
                $0.userMessage = .with {
                    $0.clientMessageID = queued.clientMessageID
                    $0.text = text
                }
            }
            let sessionID = sessionID
            runMainLoop { store.items(for: sessionID, scope: .main)?.last?.id == "itm_taken" }
            RunLoop.main.run(mode: .default, before: .now)
            drawFrame()
        }
    }

    /// Makes the agent answer count messages, one a frame, each a row appended to the
    /// conversation; returns the work of the main thread for each, until it is drawn.
    func appendTimed(_ count: Int) -> [Duration] {
        let sessionID = sessionID
        return (0..<count).map { index in
            let start = (store.items(for: sessionID, scope: .main) ?? []).count
            return Self.work {
                append(text: "Réponse \(index) : c'est fait.")
                runMainLoop { (store.items(for: sessionID, scope: .main) ?? []).count > start }
                RunLoop.main.run(mode: .default, before: .now)
                drawFrame()
            }
        }
    }
}
