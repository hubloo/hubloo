import Composer
import DesignSystem
import FeatureCore
import FeatureTesting
import Observation
import Testing

@testable import Chat
@testable import Kit

/// Escape pressed in the conversation, out of the composer.
@MainActor
@Suite struct ChatEscapeTests {
    private let history = RecordingHistory()
    private let commands = NoCommands()

    private func model(
        _ items: [Hubloo_V1_Item], state: Hubloo_V1_SessionState = .waiting,
        copy: @escaping @MainActor (String) -> Void = { _ in }
    ) -> ChatModel {
        let session = PreviewFixtures.session(ChatPreviewData.sessionID, "Auth", cwd: "/repo", state: state)
        let store = Store(
            snapshot: StoreSnapshot(machines: ["m": .init(sessions: [session], items: [session.id: items])]))
        return ChatModel(
            sessionID: session.id, store: store, outbox: ComposerOutbox(), commands: commands, history: history,
            copy: copy)
    }

    private var conversation: [Hubloo_V1_Item] {
        var builder = ItemBuilder()
        builder.user("un")
        builder.text("réponse")
        builder.user("deux")
        builder.tool("Agent", input: #"{"subagent_type":"Explore"}"#)
        return builder.items
    }

    @Test func escapeInTheConversationStopsTheAgentAtWork() async {
        let model = model(conversation, state: .working)
        #expect(model.stopsOnEscape)
        #expect(model.escapeInConversation())
        for _ in 0..<1000 where commands.interrupts == 0 { await Task.yield() }
        #expect(commands.interrupts == 1)
    }

    @Test func aDoubleEscapeInTheConversationStartsTheRewindOnceTheAgentStopped() {
        let model = model(conversation)
        let start = ContinuousClock.now
        #expect(!model.escapeInConversation(at: start), "a single press has nothing to stop")
        #expect(model.escapeInConversation(at: start + .milliseconds(100)))
        #expect(model.rewind?.selected.text == "deux")
    }

    @Test func escapeInTheConversationLeavesTheKeyWhenThereIsNothingToStop() async {
        #expect(!model(conversation).escapeInConversation(), "an agent that waits has nothing to stop")

        let working = model(conversation, state: .working)
        working.startRewind()
        #expect(!working.stopsOnEscape, "the rewind takes Escape")
        #expect(!working.escapeInConversation())
        working.cancelRewind()
        working.openAgent("tu_4")
        #expect(working.openedAgent != nil)
        #expect(!working.escapeInConversation(), "the chat of a sub-agent stops nothing")
        for _ in 0..<100 { await Task.yield() }
        #expect(commands.interrupts == 0)
    }
}
