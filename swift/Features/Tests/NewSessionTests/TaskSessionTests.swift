import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import NewSession

/// The first message of a chat of a task, which names the task the session is for.
@MainActor @Suite struct TaskSessionTests {
    private let transport = FakeTransport()

    private func store() async -> Store {
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        answersMachine(transport)
        return await Store.connected(machine: "mac", transport: transport, local: true)
    }

    /// model is a new session of the task tsk_1, ready to be sent.
    private func model(role: Hubloo_V1_TaskRole?) -> NewSessionModel {
        let model = NewSessionModel()
        model.machineID = "mac"
        model.folder = "/Users/me/dev/api"
        model.text = "Cut it in two"
        model.task = role.map {
            TaskChat(task: SessionTask(id: "tsk_1", role: $0), machineID: "mac", folder: "/Users/me/dev/api")
        }
        model.take(
            .with {
                $0.branch = "main"
                $0.worksites = [.with { $0.provider = "colony" }]
            }, machineID: "mac", folder: "/Users/me/dev/api")
        return model
    }

    private func send(_ model: NewSessionModel, in store: Store) async {
        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()),
            pins: NoPinnedKeys())
    }

    private func requests() throws -> [Hubloo_V1_CreateSessionRequest] {
        try transport.requests.filter { $0.path == "/v1/sessions" }.map {
            try Hubloo_V1_CreateSessionRequest(serializedBytes: $0.body)
        }
    }

    @Test func aNewChatOfATaskIsAnOrdinarySessionThatNamesIt() async throws {
        let store = await store()
        await send(model(role: .chat), in: store)
        await send(model(role: nil), in: store)

        let sent = try requests()
        #expect(sent.map(\.taskID) == ["tsk_1", ""])
        #expect(sent.map(\.taskRole) == [.chat, .unspecified])
        #expect(sent[0].settings == sent[1].settings, "the same settings, the same worksite")
        #expect(sent[0].settings.worksite == "colony")
        #expect(sent[0].cwd == sent[1].cwd)
        await store.disconnect(machine: "mac")
    }

    @Test func theSmallChatNeverWorksInAWorksite() async throws {
        let store = await store()
        await send(model(role: .panel), in: store)

        let sent = try #require(try requests().first)
        #expect(sent.taskRole == .panel)
        #expect(sent.settings.hasWorksite)
        #expect(sent.settings.worksite.isEmpty, "the folder itself")
        await store.disconnect(machine: "mac")
    }

    @Test func aRefusalKeepsTheTask() async {
        let store = await store()
        transport.on("POST", "/v1/sessions", failWith: "INTERNAL", status: 500)
        let model = model(role: .chat)
        await send(model, in: store)

        #expect(model.phase == .failed)
        #expect(model.text == "Cut it in two")
        #expect(model.task?.task.id == "tsk_1")
        await store.disconnect(machine: "mac")
    }

    @Test func theColumnShowsTheSessionOnceItsMessageIsInPlace() {
        #expect(SmallChatStart.waiting.sessionToShow(held: nil) == nil)
        #expect(SmallChatStart.waiting.sessionToShow(held: "ses_1") == "ses_1", "a chat begun before")
        #expect(SmallChatStart.sending.sessionToShow(held: "ses_1") == nil, "the message is still moving")
        #expect(SmallChatStart.started("ses_1").sessionToShow(held: nil) == "ses_1", "its event may be late")
    }
}
