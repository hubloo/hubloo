import Chat
import DesignSystem
import FeatureTesting
import Kit
import XCTest

/// The full measurement of the chat, on a long session of 2,000 items and on a short one ending on
/// a long answer: what opening, scrolling, streaming, typing, opening a detail, resizing and zooming
/// cost the main thread, and the signposts of the work behind them. Each test prints a line starting with PERF; none fails on a
/// number, which ChatBudgetTests does for a few of them. Built in release: make perf-swift.
@MainActor
final class ChatPerformanceTests: XCTestCase {
    override func setUpWithError() throws {
        try ChatHarness.skipInDebug()
    }

    override func tearDown() async throws {
        await MainActor.run {
            ChatHarness.closeAll()
            Zoom.apply(.actualSize)
        }
    }

    func testOpenLongSession() {
        report("open long", work: (0..<3).map { _ in ChatHarness().open() })
    }

    func testOpenShortSession() {
        report("open short", work: (0..<5).map { _ in ChatHarness(itemCount: 30, endsWithLongAnswer: true).open() })
    }

    func testScrollLongSession() {
        let harness = ChatHarness()
        harness.open()
        harness.settle()
        report("scroll long", frames: harness.scroll(by: -40, frames: 300))
    }

    func testScrollShortSession() {
        let harness = ChatHarness(itemCount: 30, endsWithLongAnswer: true)
        harness.open()
        harness.settle()
        report("scroll short", frames: harness.scroll(by: -20, frames: 120))
    }

    func testStreamIntoLongSession() throws {
        let harness = ChatHarness(streaming: true)
        harness.open()
        harness.settle()
        report("stream long", frames: try XCTUnwrap(harness.stream(LiveTextScript())))
    }

    func testStreamIntoShortSession() throws {
        let harness = ChatHarness(itemCount: 30, endsWithLongAnswer: true, streaming: true)
        harness.open()
        harness.settle()
        report("stream short", frames: try XCTUnwrap(harness.stream(LiveTextScript())))
    }

    func testTypeInShortSession() throws {
        let harness = ChatHarness(itemCount: 30, endsWithLongAnswer: true)
        harness.open()
        harness.settle()
        report("type short", frames: try XCTUnwrap(harness.type(ChatHarness.typedMessage)))
    }

    func testTypeInLongDraft() throws {
        let harness = ChatHarness(itemCount: 30, endsWithLongAnswer: true)
        harness.open()
        harness.fill(ChatHarness.longDraft())
        report("type long draft", frames: try XCTUnwrap(harness.type(ChatHarness.typedMessage)))
    }

    func testMoveCaretInLongDraft() throws {
        let harness = ChatHarness(itemCount: 30, endsWithLongAnswer: true)
        harness.open()
        harness.fill(ChatHarness.longDraft())
        report("caret long draft", frames: try XCTUnwrap(harness.press(ChatHarness.caretMoves())))
    }

    /// Rendering an answer at each of its deltas, as the row being written does, apart from the
    /// views.
    func testRenderStreamingAnswer() {
        var text = ""
        let texts = LiveTextScript().deltas.map { delta in
            text += delta.text
            return text
        }
        report(
            "render stream",
            work: (0..<5).map { _ in
                ChatHarness.work {
                    let cache = RenderCache()
                    for text in texts { _ = cache.markdown(text, id: "itm", isStreaming: true) }
                }
            })
    }

    func testToggleDetailsInLongSession() {
        let harness = ChatHarness()
        harness.open()
        harness.settle()
        report("toggle long", frames: harness.toggleDetails(40))
    }

    func testToggleDetailsInShortSession() {
        let harness = ChatHarness(itemCount: 30)
        harness.open()
        harness.settle()
        report("toggle short", frames: harness.toggleDetails(40))
    }

    func testResizeLongSession() {
        let harness = ChatHarness()
        harness.open()
        harness.settle()
        report("resize long", frames: harness.resize(frames: 160))
    }

    func testZoomLongSession() {
        let harness = ChatHarness()
        harness.open()
        harness.settleUntilLaidOut()
        _ = harness.scroll(by: -4_000, frames: 1)
        harness.settle()
        var changes: [Duration] = []
        var after: [Duration] = []
        for zoom in [Zoom(percent: 110), Zoom(percent: 120), .actualSize, Zoom(percent: 90), .actualSize] {
            let frames = harness.zoom(to: zoom, framesAfter: 60)
            changes.append(frames[0])
            after += frames.dropFirst()
        }
        report("zoom long change", frames: changes)
        report("zoom long after", frames: after)
    }

    func testResizeShortSession() {
        let harness = ChatHarness(itemCount: 30, endsWithLongAnswer: true)
        harness.open()
        harness.settle()
        report("resize short", frames: harness.resize(frames: 160))
    }

    func testResizeWideLongSession() {
        let harness = ChatHarness()
        harness.open(size: ChatHarness.wideWindow)
        harness.settle()
        report("resize wide long", frames: harness.resize(frames: 160))
    }

    func testResizeWideShortSession() {
        let harness = ChatHarness(itemCount: 30, endsWithLongAnswer: true)
        harness.open(size: ChatHarness.wideWindow)
        harness.settle()
        report("resize wide short", frames: harness.resize(frames: 160))
    }

    func testScrollWideLongSession() {
        let harness = ChatHarness()
        harness.open(size: ChatHarness.wideWindow)
        harness.settle()
        report("scroll wide long", frames: harness.scroll(by: -40, frames: 300))
    }

    func testStreamIntoWideLongSession() throws {
        let harness = ChatHarness(streaming: true)
        harness.open(size: ChatHarness.wideWindow)
        harness.settle()
        report("stream wide long", frames: try XCTUnwrap(harness.stream(LiveTextScript())))
    }

    // MARK: - Metrics

    /// Opening the long session: its time, its CPU, and the building of its rows.
    func testOpenMetrics() {
        let metrics: [XCTMetric] = [XCTClockMetric(), XCTCPUMetric(), ChatSignpost.buildTranscript]
        measure(metrics: metrics) {
            let harness = ChatHarness()
            harness.open()
            harness.close()
        }
    }

    /// Streaming an answer into the long session: its time, its CPU, the store showing the text and
    /// the Markdown rendered.
    func testStreamMetrics() {
        let script = LiveTextScript(tokenCount: 600)
        let metrics: [XCTMetric] = [
            XCTClockMetric(), XCTCPUMetric(), ChatSignpost.applyLiveText, ChatSignpost.renderMarkdown,
            ChatSignpost.highlight,
        ]
        measure(metrics: metrics) {
            let harness = ChatHarness(streaming: true)
            harness.open()
            _ = harness.stream(script)
            harness.close()
        }
    }

    /// Rendering the Markdown of every message of the long session, its code colored.
    func testRenderMetrics() {
        let texts = SyntheticSession().items.compactMap { item -> String? in
            if case .agentText(let text) = item.content { text.text } else { nil }
        }
        measure(metrics: [XCTClockMetric(), XCTCPUMetric(), ChatSignpost.renderMarkdown, ChatSignpost.highlight]) {
            let cache = RenderCache()
            for (index, text) in texts.enumerated() {
                _ = cache.markdown(text, id: "\(index)")
            }
        }
    }

    private func report(_ name: String, work: [Duration]) {
        let milliseconds = work.map { Int($0 / .milliseconds(1)) }.sorted()
        print("PERF \(name) median=\(milliseconds[milliseconds.count / 2])ms runs=\(milliseconds)")
    }

    private func report(_ name: String, frames: [Duration]) {
        print("PERF \(name) \(FrameStats(frames))")
    }
}

/// The signposts of the chat, as metrics.
enum ChatSignpost {
    static var buildTranscript: XCTOSSignpostMetric { metric("chat", "BuildTranscript") }
    static var renderMarkdown: XCTOSSignpostMetric { metric("chat", "RenderMarkdown") }
    static var applyLiveText: XCTOSSignpostMetric { metric("store", "ApplyLiveText") }
    static var highlight: XCTOSSignpostMetric { metric("rendering", "Highlight") }

    private static func metric(_ category: String, _ name: String) -> XCTOSSignpostMetric {
        XCTOSSignpostMetric(subsystem: "com.hubloo.app", category: category, name: name)
    }
}
