import DesignSystem
import Foundation
import Kit
import SwiftProtobuf
import Testing

@testable import Chat

@Suite struct ToolClockTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func call(
        _ name: String, input: String = "{}", status: Hubloo_V1_ToolCallStatus = .running, start: Date?
    ) -> Hubloo_V1_ToolCall {
        var call = Hubloo_V1_ToolCall()
        call.name = name
        call.inputJson = input
        call.status = status
        if let start { call.startTime = Google_Protobuf_Timestamp(date: start) }
        return call
    }

    private func entry(_ name: String, input: String, status: Hubloo_V1_ToolCallStatus = .running) -> ToolEntry {
        ToolEntry(id: "e", calls: [call(name, input: input, status: status, start: start)])
    }

    @Test func aRunningCommandCountsFromItsStartWithinItsTimeout() {
        let row = ToolPresentation.row(for: entry("Bash", input: #"{"command":"make test"}"#))
        #expect(row.clock == RunningClock(start: start, limit: 120))
    }

    @Test(arguments: [
        (#"{"command":"make","timeout":300000}"#, 300.0),
        (#"{"command":"make","timeout":1500}"#, 1.5),
        (#"{"command":"make","timeout":1200000}"#, 600.0),
        (#"{"command":"make","timeout":0}"#, 120.0),
    ])
    func aCommandIsAllowedTheTimeoutItAsksFor(input: String, limit: TimeInterval) {
        #expect(ToolPresentation.row(for: entry("Bash", input: input)).clock?.limit == limit)
    }

    @Test func aCommandLeftInTheBackgroundHasNoTimeout() throws {
        let row = ToolPresentation.row(
            for: entry("Bash", input: #"{"command":"npm run dev","run_in_background":true,"timeout":60000}"#))
        let clock = try #require(row.clock)
        #expect(clock.limit == nil)
    }

    @Test func anyToolRunningCountsWithoutALimit() {
        #expect(ToolPresentation.row(for: entry("WebFetch", input: #"{"url":"https://a.dev"}"#)).clock?.limit == nil)
        #expect(ToolPresentation.row(for: entry("mcp__github__list", input: "{}")).clock?.start == start)
        #expect(ToolPresentation.row(for: entry("Read", input: #"{"file_path":"/a.ts"}"#)).clock?.start == start)
    }

    @Test func aToolDoneOrNotStartedHasNoClock() {
        #expect(ToolPresentation.row(for: entry("Bash", input: "{}", status: .succeeded)).clock == nil)
        #expect(ToolPresentation.row(for: entry("Bash", input: "{}", status: .failed)).clock == nil)
        // A call that waits for the user, or that a service which does not tell the start sent.
        let waiting = ToolEntry(id: "e", calls: [call("Bash", start: nil)])
        #expect(ToolPresentation.row(for: waiting).clock == nil)
    }

    @Test func readsMergedInOneLineCountFromTheOneRunning() {
        let reads = ToolEntry(
            id: "e",
            calls: [
                call("Read", input: #"{"file_path":"/a.ts"}"#, status: .succeeded, start: start),
                call("Read", input: #"{"file_path":"/b.ts"}"#, start: start.addingTimeInterval(12)),
                call("Read", input: #"{"file_path":"/c.ts"}"#, start: start.addingTimeInterval(14)),
            ])
        #expect(ToolPresentation.row(for: reads).clock == RunningClock(start: start.addingTimeInterval(12)))
    }

    @Test func aSubAgentCountsFromTheStartOfItsCallWhileItWorks() {
        var builder = ItemBuilder()
        builder.tool("Agent", input: #"{"description":"audit"}"#, status: .running)
        builder.tool("Agent", input: #"{"description":"profile"}"#, status: .succeeded)
        var items = builder.items
        for index in items.indices {
            items[index].toolCall.startTime = Google_Protobuf_Timestamp(date: start.addingTimeInterval(Double(index)))
        }

        let rows = TranscriptBuilder().rows(for: items)

        guard case .agents(_, let agents) = rows.first else {
            Issue.record("unexpected rows \(rows.map(\.id))")
            return
        }
        #expect(agents.map(\.start) == [start, nil])
    }
}
