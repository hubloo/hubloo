import Composer
import FeatureCore
import Testing

@testable import Chat
@testable import Kit

/// A hit of the search opens the conversation of its session, even over the chat of a sub-agent
/// left open in it.
@MainActor
@Suite struct SearchHitChatTests {
    private func model(_ items: [Hubloo_V1_Item]) -> ChatModel {
        let session = PreviewFixtures.session(ChatPreviewData.sessionID, "Auth", cwd: "/repo", state: .waiting)
        let store = Store(
            snapshot: StoreSnapshot(machines: ["m": .init(sessions: [session], items: [session.id: items])]))
        return ChatModel(
            sessionID: session.id, store: store, outbox: ComposerOutbox(), commands: NoCommands(),
            history: RecordingHistory())
    }

    @Test func aHitOfTheSessionClosesTheChatOfTheSubAgentOpen() {
        var builder = ItemBuilder()
        builder.user("go")
        builder.tool("Agent", input: #"{"description":"audit","prompt":"Audit the routes.","subagent_type":"Explore"}"#)
        builder.text("found")
        var items = builder.items
        items[2].agentID = "tu_2"
        let model = model(items)
        let conversation = model.rows.map(\.id)
        let navigation = Navigation(selection: .session(model.sessionID))
        model.openAgent("tu_2")
        #expect(model.openedAgent != nil)

        navigation.openMainChat("ses_other")
        model.follow(navigation.mainChatRequest)
        #expect(model.openedAgent != nil, "a hit of another session leaves this chat alone")

        navigation.openMainChat(model.sessionID)
        model.follow(navigation.mainChatRequest)
        #expect(model.openedAgent == nil)
        #expect(model.rows.map(\.id) == conversation)
        #expect(!conversation.contains(items[2].id), "the conversation holds nothing of the sub-agent")
    }
}
