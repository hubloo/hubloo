import Composer
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Synchronization
import Testing

@testable import Chat

/// LiveFlag is what the service says of whether a terminal writes the session.
final class LiveFlag: Sendable {
    private let state = Mutex(true)

    var value: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

@MainActor
@Suite struct ChatReadOnlyTests {
    let transport = FakeTransport()
    let live = LiveFlag()

    private func answerTheSession() {
        transport.on("GET", "/v1/sessions/ses_1") { [live] _ in
            Hubloo_V1_GetSessionResponse.with {
                $0.session = PreviewFixtures.session("ses_1", "Auth", cwd: "/repo", state: .waiting)
                $0.session.imported = true
                $0.session.isLive = live.value
            }
        }
        transport.on("GET", "/v1/sessions/ses_1/items", answer: Hubloo_V1_ListItemsResponse())
    }

    private func chat() async -> (ChatModel, Store) {
        var imported = PreviewFixtures.session("ses_1", "Auth", cwd: "/repo", state: .waiting, archived: true)
        imported.imported = true
        let store = await Store.connected(
            machine: PreviewFixtures.machineID, transport: transport, sessions: [imported])
        return (ChatModel(sessionID: "ses_1", store: store, outbox: ComposerOutbox(), commands: NoCommands()), store)
    }

    @Test func anImportedSessionATerminalWritesOpensReadOnly() async {
        answerTheSession()
        let (model, store) = await chat()
        #expect(!model.isReadOnly)

        await model.load()

        #expect(model.isReadOnly)
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func theComposerComesBackOnceTheTerminalLetsGo() async {
        answerTheSession()
        let (model, store) = await chat()
        await model.load()
        #expect(model.isReadOnly)

        live.value = false
        await model.followLiveness(every: .milliseconds(1))

        #expect(!model.isReadOnly)
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func aWritableSessionIsNotFollowed() async {
        answerTheSession()
        live.value = false
        let (model, store) = await chat()

        await model.followLiveness(every: .milliseconds(1))

        #expect(transport.requests.isEmpty)
        await store.disconnect(machine: PreviewFixtures.machineID)
    }
}
