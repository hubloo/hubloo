import FeatureTesting
import Kit
import XCTest

@testable import Chat

/// The messages between agents in the largest sessions, of 20,000 and 76,000 items with a few
/// dozen SendMessage among them: naming their recipients when the rows are built again for an item
/// that comes costs a lookup per message left unnamed, never a walk over every row. Built in
/// release: make perf-swift-budget.
@MainActor
final class PeerMessageScaleTests: XCTestCase {
    /// The work of naming the recipients when every message is named: next to nothing.
    static let resolvedBudget: Duration = .microseconds(20)
    /// The same with a dozen messages to agents no call names, looked up again at each build.
    static let unresolvedBudget: Duration = .microseconds(200)
    /// The rows built whole from those assembled, which copies them once: the budget of an item
    /// that comes leaves room for the rest.
    static let finishBudget: [Int: Duration] = [20_000: .milliseconds(3), 76_000: .milliseconds(8)]

    override func setUpWithError() throws {
        try ChatHarness.skipInDebug()
    }

    func testNamingTheRecipientsIn20000ItemsCostsAsManyLookupsAsMessagesUnnamed() throws {
        try measure(itemCount: 20_000)
    }

    func testNamingTheRecipientsIn76000ItemsCostsAsManyLookupsAsMessagesUnnamed() throws {
        try measure(itemCount: 76_000)
    }

    private func measure(itemCount: Int) throws {
        let name = "\(itemCount / 1_000)k"
        for unknown in [0, 12] {
            let items = Self.items(itemCount: itemCount, named: 24, unknown: unknown)
            let builder = TranscriptBuilder()
            let assembled = builder.assemble(items[...])
            XCTAssertEqual(assembled.unresolved.count, unknown)
            let resolve = Self.median(runs: 50) { clock in
                // The messages finish names, those left unnamed alone: the copy is not the naming.
                clock.measure {
                    for index in assembled.unresolved {
                        _ = assembled.resolved(assembled.rows[index], known: [:])
                    }
                }
            }
            let finish = Self.median(runs: 20) { clock in
                var rows = RowList()
                return clock.measure { builder.finish(assembled, into: &rows) }
            }
            var rows = RowList()
            builder.finish(assembled, into: &rows)
            let named = rows.filter { row in
                if case .peerMessage(let message) = row, case .agent(_, _?) = message.recipient { true } else { false }
            }
            XCTAssertEqual(named.count, 24, "the messages to the agents of the session name them")
            print("PERF peers \(name) unnamed=\(unknown) resolve=\(resolve) finish=\(finish)")
            XCTAssertLessThanOrEqual(resolve, unknown == 0 ? Self.resolvedBudget : Self.unresolvedBudget)
            XCTAssertLessThanOrEqual(finish, try XCTUnwrap(Self.finishBudget[itemCount]))
        }
    }

    private static func median(runs: Int, _ run: (ContinuousClock) -> Duration) -> Duration {
        let clock = ContinuousClock()
        let durations = (0..<runs).map { _ in run(clock) }.sorted()
        return durations[durations.count / 2]
    }

    /// A synthetic session with a dozen sub-agents started near its top, then messages spread
    /// through it: named to those agents by their ids, and unknown to agents no call names.
    static func items(itemCount: Int, named: Int, unknown: Int) -> [Hubloo_V1_Item] {
        var items = SyntheticSession(itemCount: itemCount).items
        let agentIDs = (0..<12).map { String(format: "a%016x", 0xabc0 + $0) }
        for (index, agentID) in agentIDs.enumerated().reversed() {
            items.insert(
                item(
                    "itm_agent_\(index)", tool: "Agent",
                    input: #"{"description":"Agent \#(index)","prompt":"Look.","subagent_type":"Explore"}"#,
                    output: "Done.\nagentId: \(agentID) (internal ID)"),
                at: 10)
        }
        let total = named + unknown
        for index in (0..<total).reversed() {
            let recipient =
                index < named ? agentIDs[index % agentIDs.count] : String(format: "a%016x", 0xdead00 + index)
            let position = 40 + (items.count - 40) * index / total
            items.insert(
                item(
                    "itm_message_\(index)", tool: "SendMessage", input: #"{"to":"\#(recipient)","message":"Go on."}"#,
                    output: #"{"success":true,"message":"Message sent."}"#),
                at: position)
        }
        return items
    }

    private static func item(_ id: String, tool: String, input: String, output: String) -> Hubloo_V1_Item {
        var call = Hubloo_V1_ToolCall()
        call.toolUseID = "tu_\(id)"
        call.name = tool
        call.inputJson = input
        call.output = output
        call.status = .succeeded
        var item = Hubloo_V1_Item()
        item.id = id
        item.content = .toolCall(call)
        return item
    }
}
