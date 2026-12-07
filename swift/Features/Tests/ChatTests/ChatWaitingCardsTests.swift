import FeatureCore
import Testing

@testable import Chat
@testable import Kit

/// The cards a message of the composer answers: those the chat shows waiting.
@MainActor
@Suite struct ChatWaitingCardsTests {
    private func card(_ id: String, _ state: Hubloo_V1_CardState) -> Hubloo_V1_Card {
        .with {
            $0.cardID = id
            $0.title = "Deploy"
            $0.fallbackText = "Deploy to staging."
            $0.state = state
            $0.approval = .with { $0.action = "Deploy" }
        }
    }

    @Test func theComposerAnswersTheWaitingCardsTheChatShowsAlone() {
        var builder = ItemBuilder()
        builder.user("deploy it")
        builder.card(card("crd_1", .waiting))
        builder.card(card("crd_2", .answered))
        builder.user("and the docs")
        builder.card(card("crd_3", .waiting))
        let session = PreviewFixtures.session(ChatPreviewData.sessionID, "Cards", cwd: "/repo", state: .waiting)
        let machine = StoreSnapshot.MachineSnapshot(
            sessions: [session], items: [session.id: builder.items], itemScopes: [session.id: .main])
        let store = Store(snapshot: StoreSnapshot(machines: ["m": machine]), flushInterval: .zero)
        let model = ChatModel(sessionID: session.id, store: store, commands: NoCommands())
        #expect(model.composer.waitingCardIDs() == ["crd_1", "crd_3"])

        // The rewind to the second message takes it and the card after it out of the conversation.
        store.itemLists[ItemList(sessionID: session.id, scope: .main)] = Array(builder.items.prefix(3))

        #expect(model.composer.waitingCardIDs() == ["crd_1"], "a card the rewind took out is answered no more")
    }
}
