import AppKit
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import SwiftUI
import Testing

@testable import NewSession

/// WrongPin is the key no machine of a test holds.
private struct WrongPin: PinnedKeys {
    func pinnedKeyID(of machineID: String) -> String? { "another key" }
}

/// A chat of a task whose agent starts on the brief without a word of the user: sent as it opens.
@MainActor @Suite struct IntentionStartTests {
    private let transport = FakeTransport()
    private let navigation = Navigation()

    private func store(keys: Hubloo_V1_ServerKeys? = nil) async -> Store {
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        transport.on(
            "GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = [.with { $0.id = "spc_1" }] })
        transport.on(
            "GET", "/v1/spaces/spc_1/tasks",
            answer: Hubloo_V1_ListTasksResponse.with {
                $0.tasks = [
                    .with {
                        $0.id = "share"
                        $0.spaceID = "spc_1"
                        $0.title = "Share a ride"
                        $0.folders = [
                            .with {
                                $0.name = "api"
                                $0.path = "/work/api"
                            }
                        ]
                    }
                ]
            })
        answersMachine(transport, keys: keys)
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        store.followTasks(of: "mac")
        await eventually("the tasks") { store.tasks.tree(of: "spc_1") != nil }
        navigation.tasks.isShown = true
        navigation.tasks.openSpace("spc_1")
        navigation.tasks.open("share")
        return store
    }

    private var created: [Hubloo_V1_CreateSessionRequest] {
        transport.requests.filter { $0.path == "/v1/sessions" && $0.method == "POST" }.compactMap {
            try? Hubloo_V1_CreateSessionRequest(serializedBytes: $0.body)
        }
    }

    /// The new session of the window, in a window off every screen, never ordered in.
    private func show(in store: Store, pins: any PinnedKeys = NoPinnedKeys()) -> NSWindow {
        let window = OffscreenWindow(size: CGSize(width: 900, height: 600))
        window.contentView = NSHostingView(
            rootView: NewSessionView(secrets: InMemorySecretStore())
                .environment(\.pinnedKeys, pins)
                .previewEnvironment(.light, store: store, navigation: navigation))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func settle(_ window: NSWindow, _ what: String, until done: () -> Bool) async {
        await eventually(what) {
            if done() { return true }
            window.contentView?.layoutSubtreeIfNeeded()
            return false
        }
    }

    @Test func thePressCreatesTheSessionWithTheSettingsOfAnyOther() async throws {
        let store = await store()
        navigation.startIntention(of: "share", in: store.tasks)
        let chat = try #require(navigation.newSessionTask)
        let window = show(in: store)
        await settle(window, "the session") { !created.isEmpty }

        let sent = try #require(created.first)
        #expect(sent.taskID == "share")
        #expect(sent.taskRole == .chat)
        #expect(sent.taskStart == .intention)
        #expect(sent.language == "en")
        #expect(sent.cwd == "/work/api")
        #expect(sent.clientMessageID == chat.startID)
        #expect(sent.text.isEmpty)
        let ordinary = NewSessionModel()
        (ordinary.machineID, ordinary.folder, ordinary.text) = ("mac", "/work/api", "Hello")
        await ordinary.send(
            in: store, settings: PreviewFixtures.settingsModel().settings,
            builder: SessionSettingsBuilder(secrets: InMemorySecretStore()), pins: NoPinnedKeys())
        #expect(created.count == 2)
        #expect(created.last?.settings == sent.settings)
        await store.disconnect(machine: "mac")
    }

    @Test func itShowsTheNameOfTheTaskAlone() async throws {
        let store = await store()
        let chat = try #require(TaskChat.intention(of: "share", in: store.tasks, startID: "start_1"))
        let top = try #require(TaskChatTop.Content(of: chat, in: store.tasks))
        #expect(top.title == "Share a ride")
        #expect(top.opening == nil, "the message of the service opens the chat")

        let written = try #require(TaskChat.new(of: "share", in: store.tasks))
        let asked = try #require(TaskChatTop.Content(of: written, in: store.tasks))
        #expect(asked.title == "Share a ride")
        #expect(asked.opening == TaskOpening(title: "Share a ride", folders: ["api"]))
        await store.disconnect(machine: "mac")
    }

    @Test func itCountsAsSentBeforeTheServiceAnswersAndIsSentOnce() async throws {
        let store = await store()
        let chat = try #require(TaskChat.intention(of: "share", in: store.tasks, startID: "start_1"))
        let model = NewSessionModel(now: { Date(timeIntervalSince1970: 1_000_000) })
        let builder = SessionSettingsBuilder(secrets: InMemorySecretStore())
        func start(_ chat: TaskChat) -> Task<Void, any Error>? {
            model.start(chat, in: store, settings: AppSettings(), builder: builder, pins: NoPinnedKeys())
        }

        let starting = try #require(start(chat))
        #expect(model.phase == .sending)
        #expect(model.sentAt == Date(timeIntervalSince1970: 1_000_000), "the line of the activity runs")
        #expect(start(chat) == nil, "it is on its way")
        try await starting.value
        #expect(model.phase == .created("ses_1"))
        #expect(created.map(\.clientMessageID) == ["start_1"])

        let written = TaskChat(task: SessionTask(id: "share"), machineID: "mac", folder: "/work/api")
        model.reset()
        #expect(start(written) == nil, "its user writes first")
        #expect(model.phase == .composing)
        await store.disconnect(machine: "mac")
    }

    @Test(arguments: [("INVALID_ARGUMENT", 400), ("TASK_NOT_FOUND", 404)])
    func aRefusalIsToldOnThePageItWasAskedFrom(code: String, status: Int) async throws {
        let store = await store()
        transport.on("POST", "/v1/sessions", failWith: code, status: status)
        navigation.startIntention(of: "share", in: store.tasks)
        let refused = try #require(navigation.newSessionTask)
        let window = show(in: store)

        await settle(window, "the way back") { navigation.tasks.isShown }

        #expect(navigation.tasks.failure == "The session could not start")
        #expect(navigation.tasks.place == .task("share"))
        #expect(store.sessions().isEmpty)
        navigation.startIntention(of: "share", in: store.tasks)
        #expect(navigation.newSessionTask != refused, "the service answered: the next press is another command")
        await store.disconnect(machine: "mac")
    }

    @Test func aServiceThatIsAwayKeepsTheIdentifierForTheNextPress() async throws {
        let store = await store()
        transport.on("POST", "/v1/sessions") { _ in throw URLError(.networkConnectionLost) }
        navigation.startIntention(of: "share", in: store.tasks)
        let away = try #require(navigation.newSessionTask)
        let window = show(in: store)

        await settle(window, "the way back") { navigation.tasks.isShown }

        #expect(navigation.tasks.failure == "The session could not start")
        #expect(store.sessions().isEmpty)
        navigation.startIntention(of: "share", in: store.tasks)
        #expect(navigation.newSessionTask == away, "it may have made the session before it left")
        await store.disconnect(machine: "mac")
    }

    @Test func aMachineWhoseKeysAreNotProvenGetsNothing() async throws {
        let store = await store(keys: try ServiceKeys.vectors().keys)
        navigation.startIntention(of: "share", in: store.tasks)
        let window = show(in: store, pins: WrongPin())

        await settle(window, "the way back") { navigation.tasks.isShown }

        #expect(navigation.tasks.failure == SendFailure.keysUnproven.text)
        #expect(created.isEmpty)
        await store.disconnect(machine: "mac")
    }

    @Test func aRefusalLeavesTheUserWhereTheyWent() async throws {
        let store = await store()
        transport.on("POST", "/v1/sessions", failWith: "INTERNAL", status: 500)
        navigation.startIntention(of: "share", in: store.tasks)
        let window = show(in: store)
        navigation.open("ses_2")

        await settle(window, "the refusal") { navigation.tasks.failure != nil }

        #expect(navigation.selectedSessionID == "ses_2")
        #expect(!navigation.tasks.isShown)
        await store.disconnect(machine: "mac")
    }
}
