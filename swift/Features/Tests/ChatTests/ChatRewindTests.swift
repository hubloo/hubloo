import Composer
import FeatureCore
import FeatureTesting
import Testing

@testable import Chat
@testable import Kit

/// What a rewind brings back to the composer through the store.
@MainActor
@Suite struct ChatRewindTests {
    private let commands = NoCommands()

    @Test func aRewindBringsBackToTheComposerTheMessagesTheUserTypedAlone() async throws {
        let transport = FakeTransport()
        var message = Hubloo_V1_Item()
        message.id = "itm_1"
        message.sessionID = "ses_1"
        message.userMessage.clientMessageID = "msg_1"
        let clicked = Hubloo_V1_UserMessage.with {
            $0.text = "The user clicked “Pause” on the card “PostgreSQL migration”."
            $0.cardAction = .with {
                $0.cardID = "crd_2"
                $0.actionID = "pause"
            }
        }
        let received = Hubloo_V1_UserMessage.with {
            $0.text = "The execution goes on."
            $0.sender = .with { $0.name = "Hubloo" }
        }
        transport.on(
            "POST", "/v1/sessions/ses_1/rewind",
            answer: Hubloo_V1_RewindSessionResponse.with {
                $0.dropped = [.with { $0.text = "plus tard" }, clicked, received, .with { $0.text = "et ensuite" }]
            })
        transport.on(
            "GET", "/v1/sessions/ses_1/items",
            answer: Hubloo_V1_ListItemsResponse.with { $0.items = [message] })
        let session = PreviewFixtures.session("ses_1", "Auth", cwd: "/repo", state: .waiting)
        let store = await Store.connected(machine: "m", transport: transport, sessions: [session])
        try await store.loadItems(for: "ses_1")
        let model = ChatModel(sessionID: "ses_1", store: store, commands: commands)

        await model.perform(.edit, on: UserRow(id: "itm_1", itemID: "itm_1", text: "un"))

        #expect(model.composer.text == "un\n\nplus tard\n\net ensuite", "the messages the user typed come back, alone")
        await store.disconnect(machine: "m")
    }
}
