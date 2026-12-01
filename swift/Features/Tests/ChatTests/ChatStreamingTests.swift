import Composer
import FeatureCore
import FeatureTesting
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The text an agent streams, through the whole path of the app: the stream, the store and its
/// batching, the rows of the chat.
@MainActor
@Suite struct ChatStreamingTests {
    private static let machine = "mac_stream"

    /// The text the last text row of the chat shows: its item, then the text streamed into it.
    private func shownText(_ model: ChatModel) -> String {
        for row in model.rows.reversed() {
            if case .agentText(let id, let text, let followsLive) = row {
                return followsLive ? text + model.liveText(of: id) : text
            }
        }
        return ""
    }

    /// Waits, a few milliseconds at a time, for done; false when it never comes.
    private func wait(for done: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return done()
    }

    @Test func theTextGrowsDeltaByDeltaBeforeItsItemCompletes() async throws {
        let session = PreviewFixtures.session("ses_1", "Salut", cwd: "/repo", state: .working)
        let user = Hubloo_V1_Item.with {
            $0.id = "itm_user"
            $0.sessionID = "ses_1"
            $0.position = 1
            $0.userMessage = .with { $0.text = "salut" }
        }
        var answer = Hubloo_V1_Item.with {
            $0.id = "itm_text"
            $0.sessionID = "ses_1"
            $0.position = 2
            $0.agentText = .with { $0.text = "" }
        }
        let stream = ScriptedStreamTransport()
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [session] })
        transport.on("GET", "/v1/sessions/ses_1/items", answer: Hubloo_V1_ListItemsResponse.with { $0.items = [user] })
        let store = Store(
            snapshot: StoreSnapshot(machines: [Self.machine: .init(sessions: [session], items: ["ses_1": [user]])]))
        await store.connect(machine: Self.machine, client: ServiceClient(transport: transport), transport: stream)
        let model = ChatModel(sessionID: "ses_1", store: store, outbox: ComposerOutbox(), commands: NoCommands())
        await model.load()

        // The answer of the agent to « salut », in the deltas Claude Code relays word by word.
        let pieces = StreamFixture.salut
        stream.connection.pushItem(answer, seq: 1)
        var offset = 0
        var shown: [String] = []
        for piece in pieces {
            stream.connection.pushText(piece, offset: offset, item: answer.id, session: "ses_1")
            offset += piece.utf8.count
            let expected = pieces.prefix(shown.count + 1).joined()
            let arrived = await wait { shownText(model) == expected }
            #expect(arrived, "the chat shows \(expected.debugDescription), not \(shownText(model).debugDescription)")
            shown.append(shownText(model))
        }
        #expect(Set(shown).count == pieces.count, "each delta shows on its own, before the answer completes")

        answer.agentText.text = pieces.joined()
        stream.connection.pushItem(answer, seq: 2)
        #expect(await wait { model.liveText(of: answer.id).isEmpty && shownText(model) == answer.agentText.text })
        await store.disconnect(machine: Self.machine)
    }
}

/// StreamFixture holds the text deltas of answers as the service relays them from Claude Code.
enum StreamFixture {
    /// The answer to « salut », cut as the model streams it.
    static let salut = [
        "Salut", " !", " Comment", " puis", "-je", " t'aider", " aujourd'hui", " ?", " Je", " peux", " lire",
        " le", " code", ",", " lancer", " les", " tests", " ou", " ouvrir", " une", " PR", ".",
    ]
}
