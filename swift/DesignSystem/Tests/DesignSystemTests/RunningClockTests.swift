import AppKit
import Testing

@testable import DesignSystem

@Suite struct RunningClockTests {
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

    @Test func theTimeIsFollowedByTheLimitInParentheses() {
        #expect(Format.running(65, limit: 120, locale: english) == "1 min 05 s (2 min)")
        #expect(Format.running(65, limit: 120, locale: french) == "1 min 05 s (2 min)")
        #expect(Format.running(12, limit: 600, locale: english) == "12 s (10 min)")
        #expect(Format.running(48, limit: nil, locale: english) == "48 s")
    }

    @Test func theClockShowsOnlyPastItsDelay() {
        let clock = RunningClock(start: start, limit: 120)
        #expect(clock.label(at: start, locale: english) == nil)
        #expect(clock.label(at: start.addingTimeInterval(4.9), locale: english) == nil)
        #expect(clock.label(at: start.addingTimeInterval(5), locale: english) == "5 s (2 min)")
        #expect(clock.label(at: start.addingTimeInterval(65.7), locale: english) == "1 min 05 s (2 min)")
        // A start the Mac reads ahead of its own clock shows nothing rather than a negative time.
        #expect(clock.label(at: start.addingTimeInterval(-30), locale: english) == nil)
    }

    @Test func theClockChangesAtTheEndOfItsDelayThenEverySecond() {
        let clock = RunningClock(start: start)
        #expect(clock.nextChange(after: start) == start.addingTimeInterval(5))
        #expect(clock.nextChange(after: start.addingTimeInterval(-30)) == start.addingTimeInterval(5))
        #expect(clock.nextChange(after: start.addingTimeInterval(5)) == start.addingTimeInterval(6))
        #expect(clock.nextChange(after: start.addingTimeInterval(65.3)) == start.addingTimeInterval(66))
        // Past ten minutes the label writes whole minutes: it changes once a minute.
        #expect(clock.nextChange(after: start.addingTimeInterval(599.5)) == start.addingTimeInterval(600))
        #expect(clock.nextChange(after: start.addingTimeInterval(605.2)) == start.addingTimeInterval(660))
    }
}

@Suite struct RunningClockLayoutTests {
    private let width: CGFloat = 600
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func clocks(_ layout: RowLayout) -> [(RunningClock, CGRect)] {
        layout.items.compactMap { item in
            if case .clock(let clock, let frame, _) = item { (clock, frame) } else { nil }
        }
    }

    private func spinners(_ layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .spinner(let frame, _) = item { frame } else { nil }
        }
    }

    private func line(_ subject: String, result: ToolResult?, clock: RunningClock?) -> RowLayout {
        ConversationLayouts.tools(
            [
                ConversationLayouts.ToolLine(
                    id: "c",
                    content: ToolRowContent(kind: .command, subject: subject, mono: true, result: result, clock: clock),
                    isOpen: false, detailHeight: 0)
            ], width: width)
    }

    @Test func aRunningToolWritesItsClockAfterItsSpinner() throws {
        let clock = RunningClock(start: start, limit: 120)
        let layout = line("make test", result: .running, clock: clock)
        let (laid, frame) = try #require(clocks(layout).first)
        let spinner = try #require(spinners(layout).first)
        #expect(laid == clock)
        #expect(frame.minX > spinner.maxX)
        #expect(frame.maxX <= width)
        #expect(frame.width >= ConversationLayouts.clockWidth(clock))
    }

    @Test func aLongCommandLeavesRoomForItsClock() throws {
        let clock = RunningClock(start: start, limit: 600)
        let subject = String(repeating: "npm run build --workspace packages/app ", count: 10)
        let layout = line(subject, result: .running, clock: clock)
        let (_, frame) = try #require(clocks(layout).first)
        #expect(frame.maxX <= width)
        let text = try #require(layout.texts.first { $0.block.text.string.contains("npm") })
        #expect(text.origin.x + text.block.size.width < frame.minX)
    }

    @Test func aToolDoneShowsNoClock() {
        let clock = RunningClock(start: start)
        #expect(clocks(line("make test", result: nil, clock: clock)).isEmpty)
        #expect(clocks(line("make test", result: .failed, clock: clock)).isEmpty)
        #expect(clocks(line("make test", result: .running, clock: nil)).isEmpty)
    }

    @Test func aWorkingSubAgentWritesItsClockAfterItsTask() throws {
        let clock = RunningClock(start: start)
        let working = SubagentSummary(
            id: "x", name: "Explore", task: String(repeating: "read the auth module ", count: 12),
            status: .working, prompt: "Read it.", clock: clock)
        let layout = ConversationLayouts.agents(title: "Sub-agent", agents: [working], width: width)
        let (_, frame) = try #require(clocks(layout).first)
        let task = try #require(layout.texts.first { $0.block.text.string.contains("read the auth") })
        #expect(task.origin.x + task.block.size.width < frame.minX)
        // The chevron of the prompt stays clear of it.
        let chevron = try #require(layout.hits.last?.frame)
        #expect(frame.maxX <= chevron.minX)

        var done = working
        done.status = .done
        #expect(clocks(ConversationLayouts.agents(title: "Sub-agent", agents: [done], width: width)).isEmpty)
    }

    @Test func aNarrowLineShowsWhatRunsRatherThanForHowLong() {
        let clock = RunningClock(start: start, limit: 120)
        let narrow: CGFloat = 300
        let tool = ConversationLayouts.tools(
            [
                ConversationLayouts.ToolLine(
                    id: "c",
                    content: ToolRowContent(
                        kind: .mcp, subject: "github", count: "get_pull_request_review_comments", result: .running,
                        clock: clock),
                    isOpen: false, detailHeight: 0)
            ], width: narrow)
        #expect(clocks(tool).isEmpty)
        let agent = SubagentSummary(
            id: "x", name: "superpowers:code-reviewer", task: "review the branch", status: .working, prompt: "Review.",
            clock: clock)
        let agents = ConversationLayouts.agents(title: "Sub-agent", agents: [agent], width: narrow)
        #expect(clocks(agents).isEmpty)
        // At the width of a chat, both keep it.
        #expect(!clocks(line("make test", result: .running, clock: clock)).isEmpty)
        let wide = ConversationLayouts.agents(title: "Sub-agent", agents: [agent], width: width)
        #expect(clocks(wide).allSatisfy { $0.1.maxX <= (wide.hits.last?.frame.minX ?? 0) })
        #expect(!clocks(wide).isEmpty)
    }
}

/// ClockedCanvas is a row of a running command in a window that is never ordered in, whose clocks
/// read a time the test moves: nothing shows on screen.
@MainActor
private final class ClockedCanvas {
    let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 600, height: 40))
    let window = NSWindow(
        contentRect: CGRect(x: -10_000, y: -10_000, width: 600, height: 40), styleMask: .borderless,
        backing: .buffered, defer: true)
    private(set) var now: Date

    init(start: Date, elapsed: TimeInterval) {
        now = start.addingTimeInterval(elapsed)
        canvas.overlays.now = { [unowned self] in now }
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        show(RunningClock(start: start, limit: 120))
    }

    /// Gives the row the line of a command running since the start of clock.
    func show(_ clock: RunningClock) {
        canvas.rowLayout = ConversationLayouts.tools(
            [
                ConversationLayouts.ToolLine(
                    id: "c",
                    content: ToolRowContent(
                        kind: .command, subject: "make test", mono: true, result: .running, clock: clock),
                    isOpen: false, detailHeight: 0)
            ], width: 600)
        canvas.layoutSubtreeIfNeeded()
    }

    func advance(by seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }

    func close() {
        window.contentView = nil
    }
}

@MainActor @Suite struct RunningClockCanvasTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

    @Test func theClockStaysHiddenForItsFirstSeconds() {
        let row = ClockedCanvas(start: start, elapsed: 2)
        defer { row.close() }
        #expect(row.canvas.overlays.clockLabels.isEmpty)
        #expect(row.canvas.overlays.nextTick == start.addingTimeInterval(RunningClock.delay))
    }

    @Test func theClockCountsOnEverySecond() {
        let row = ClockedCanvas(start: start, elapsed: 65.3)
        defer { row.close() }
        #expect(row.canvas.overlays.clockLabels == [Format.running(65, limit: 120)])
        #expect(row.canvas.overlays.nextTick == start.addingTimeInterval(66))

        row.advance(by: 1)
        row.canvas.overlays.tick()

        #expect(row.canvas.overlays.clockLabels == [Format.running(66, limit: 120)])
        #expect(row.canvas.overlays.nextTick == start.addingTimeInterval(67))
    }

    @Test func aClockTakenByAnotherShowsNothingOfTheOneBefore() {
        let row = ClockedCanvas(start: start, elapsed: 65)
        defer { row.close() }
        #expect(row.canvas.overlays.clockLabels == [Format.running(65, limit: 120)])

        // The row now shows a command started two seconds ago, as a row taken back for another does.
        row.show(RunningClock(start: row.now.addingTimeInterval(-2), limit: 120))

        #expect(row.canvas.overlays.clockLabels.isEmpty)
    }

    @Test func aRowOutOfAWindowCountsNothing() {
        let row = ClockedCanvas(start: start, elapsed: 65)
        #expect(row.canvas.overlays.nextTick != nil)
        row.close()
        #expect(row.canvas.overlays.nextTick == nil)
    }

    @Test func theClockLeavesWithTheRunningTool() {
        let row = ClockedCanvas(start: start, elapsed: 65)
        defer { row.close() }
        row.canvas.rowLayout = ConversationLayouts.tools(
            [
                ConversationLayouts.ToolLine(
                    id: "c", content: ToolRowContent(kind: .command, subject: "make test"),
                    isOpen: false, detailHeight: 0)
            ], width: 600)
        row.canvas.layoutSubtreeIfNeeded()
        #expect(row.canvas.overlays.clockLabels.isEmpty)
        #expect(row.canvas.overlays.nextTick == nil)
    }
}
