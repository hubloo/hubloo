import FeatureCore
import Testing

@testable import Composer
@testable import Kit

/// How the composer reads the messages waiting in the queue of the agent out of the items of a
/// session: wherever they stand, and again only where the items changed.
@MainActor
@Suite struct QueueReaderTests {
    private func item(_ position: Int64, agent: String = "", _ fill: (inout Hubloo_V1_Item) -> Void) -> Hubloo_V1_Item {
        var item = Hubloo_V1_Item()
        item.id = "itm_\(position)"
        item.sessionID = Sessions.id
        item.position = position
        item.agentID = agent
        fill(&item)
        return item
    }

    private func message(_ text: String, at position: Int64, queued: Bool = true) -> Hubloo_V1_Item {
        item(position) {
            $0.userMessage = .with {
                $0.clientMessageID = "msg_\(position)"
                $0.text = text
                $0.queued = queued
            }
        }
    }

    /// The text of the agent, or of one of its sub-agents every other item.
    private func answer(_ position: Int64) -> Hubloo_V1_Item {
        item(position, agent: position % 2 == 0 ? "toolu_sub" : "") { $0.agentText = .with { $0.text = "step" } }
    }

    /// A composer on a session at work whose items, of its own agent, the store holds.
    private func composer(_ items: [Hubloo_V1_Item]) -> (ComposerModel, Store) {
        let session = Sessions.session(state: .working)
        let store = Store(
            snapshot: StoreSnapshot(machines: [
                PreviewFixtures.machineID: .init(
                    sessions: [session], items: [Sessions.id: items], itemScopes: [Sessions.id: .main])
            ]), flushInterval: .zero)
        return (ComposerModel(sessionID: Sessions.id, store: store, commands: RecordingCommands()), store)
    }

    @Test func aMessageWaitingIsListedHoweverManyItemsCameSince() {
        let items = [message("un", at: 1)] + (2..<400).map(answer)
        let (model, _) = composer(items)

        #expect(model.queuedMessages.map(\.text) == ["un"])
    }

    @Test func theQueueFollowsTheItemsThatComeAndChange() {
        let (model, store) = composer([message("fais la liste", at: 1, queued: false)] + (2..<300).map(answer))
        #expect(model.queuedMessages.isEmpty)

        store.apply(message("deux", at: 300))
        store.apply(answer(301))
        store.apply(message("trois", at: 302))
        #expect(model.queuedMessages.map(\.text) == ["deux", "trois"])

        // The agent takes the first: its item is withdrawn for a new one after what it wrote.
        store.apply(item(300) { _ in })
        store.apply(message("deux", at: 303, queued: false))
        #expect(model.queuedMessages.map(\.text) == ["trois"])
        #expect(model.queuedMessages.map(\.position) == [302])
    }

    @Test func olderItemsThatComeAreReadToo() {
        let reader = QueueReader()
        let older = [message("ancien", at: 1)]
        let recent = (2..<10).map(answer)
        #expect(reader.messages(in: recent, scope: .main, revision: 1) { _ in nil }.isEmpty)

        let waiting = reader.messages(in: older + recent, scope: .main, revision: 2) { _ in
            ItemsChange(prepended: 1, changedFrom: nil)
        }

        #expect(waiting.map(\.text) == ["ancien"])
    }

    @Test func aListReadAfterAnotherIsReadWhole() {
        let reader = QueueReader()
        let items = [message("un", at: 1)]
        #expect(reader.messages(in: [], scope: .all, revision: 5) { _ in nil }.isEmpty)

        let waiting = reader.messages(in: items, scope: .main, revision: 6) { _ in
            ItemsChange(prepended: 0, changedFrom: nil)
        }

        #expect(waiting.map(\.text) == ["un"], "nothing read in another list is kept")
    }
}
