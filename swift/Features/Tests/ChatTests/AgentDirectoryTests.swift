import Composer
import FeatureCore
import Testing

@testable import Chat
@testable import Kit

/// The names the chat of a sub-agent gives the siblings its messages go to, as the items of the
/// agent of the session change while it is open.
@MainActor
@Suite struct AgentDirectoryTests {
    private func model(_ items: [Hubloo_V1_Item]) -> ChatModel {
        let session = PreviewFixtures.session(ChatPreviewData.sessionID, "Auth", cwd: "/repo", state: .waiting)
        let store = Store(
            snapshot: StoreSnapshot(machines: ["m": .init(sessions: [session], items: [session.id: items])]))
        return ChatModel(
            sessionID: session.id, store: store, outbox: ComposerOutbox(), commands: NoCommands(),
            history: RecordingHistory())
    }

    @Test func aSubAgentChatNamesASiblingStartedOrIdentifiedAfterItOpened() {
        func agent(_ description: String, id: String?) -> String {
            id.map { "Done.\nagentId: \($0) (internal ID)" } ?? ""
        }
        var builder = ItemBuilder()
        builder.user("go")
        builder.tool(
            "Agent", input: #"{"description":"Audit","prompt":"Audit."}"#,
            output: agent("Audit", id: "a00000000000000a1"))
        builder.tool("SendMessage", input: #"{"to":"a00000000000000b2","message":"Check the routes."}"#)
        builder.tool("SendMessage", input: #"{"to":"a00000000000000c3","message":"Check the docs."}"#)
        var items = builder.items
        items[2].agentID = "tu_2"
        items[3].agentID = "tu_2"
        let model = model(items)
        model.openAgent("tu_2")
        func recipients() -> [PeerRecipient] {
            model.rows.compactMap { if case .peerMessage(let message) = $0 { message.recipient } else { nil } }
        }
        #expect(recipients() == [.agent("a00000000000000b2", label: nil), .agent("a00000000000000c3", label: nil)])

        // A sibling started after the chat opened.
        var later = ItemBuilder()
        for _ in items { later.text("") }
        later.tool(
            "Agent", input: #"{"description":"Routes","prompt":"Routes."}"#,
            output: agent("Routes", id: "a00000000000000b2"))
        later.tool("Agent", input: #"{"description":"Docs","prompt":"Docs."}"#, status: .running)
        model.store.apply(later.items[4])
        model.store.apply(later.items[5])
        #expect(
            recipients() == [.agent("a00000000000000b2", label: "Routes"), .agent("a00000000000000c3", label: nil)])

        // A sibling whose id comes with the result of its call.
        var done = later.items[5]
        done.toolCall.output = agent("Docs", id: "a00000000000000c3")
        done.toolCall.status = .succeeded
        model.store.apply(done)
        #expect(
            recipients() == [.agent("a00000000000000b2", label: "Routes"), .agent("a00000000000000c3", label: "Docs")])
    }

    @Test func aReloadThatChangesTheMiddleOfTheItemsIsReadWhole() {
        func agent(_ id: String, description: String, agentID: String) -> Hubloo_V1_Item {
            var builder = ItemBuilder()
            builder.tool(
                "Agent", input: #"{"description":"\#(description)","prompt":"Go."}"#,
                output: "Done.\nagentId: \(agentID) (internal ID)")
            var item = builder.items[0]
            item.id = id
            return item
        }
        var builder = ItemBuilder()
        builder.user("go")
        builder.text("between")
        builder.text("last")
        let ends = builder.items
        let directory = AgentDirectory()
        let before = [
            ends[0], agent("itm_routes", description: "Routes", agentID: "a00000000000000b2"), ends[1], ends[2],
        ]
        #expect(directory.directory(of: before) == ["a00000000000000b2": "Routes"])
        // The same count and the same ends, another middle: the call of Routes went, Docs came.
        let after = [ends[0], ends[1], agent("itm_docs", description: "Docs", agentID: "a00000000000000c3"), ends[2]]
        #expect(directory.directory(of: after) == ["a00000000000000c3": "Docs"])
    }
}
