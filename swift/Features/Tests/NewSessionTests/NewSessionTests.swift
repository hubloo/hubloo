import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Synchronization
import Testing

@testable import NewSession

private let now = Date(timeIntervalSince1970: 1_000_000)

/// SlowFirstTransport lets its first requests hang, as a service that took them but never answered,
/// then creates the session; it records the identifier of every message.
private final class SlowFirstTransport: Transport {
    private let state = Mutex<(hanging: Int, ids: [String])>((0, []))

    init(hanging: Int) {
        state.withLock { $0.hanging = hanging }
    }

    var clientMessageIDs: [String] { state.withLock { $0.ids } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = try Hubloo_V1_CreateSessionRequest(serializedBytes: request.body)
        let hangs = state.withLock { state in
            state.ids.append(body.clientMessageID)
            state.hanging -= 1
            return state.hanging >= 0
        }
        if hangs { try await Task.sleep(for: .seconds(3600)) }
        let answer = Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" }
        return HTTPResponse(status: 200, body: try answer.serializedData())
    }
}

/// SilentTransport never answers, as a service that hangs.
private struct SilentTransport: Transport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await Task.sleep(for: .seconds(3600))
        throw CancellationError()
    }
}

private func session(
    _ id: String, machine: String = "mac", cwd: String = "/Users/me/dev/api", archived: Bool = false,
    createdMinutesAgo: Double = 0
) -> Hubloo_V1_Session {
    var session = PreviewFixtures.session(
        id, "Title", cwd: cwd, state: .done, archived: archived, createdMinutesAgo: createdMinutesAgo, now: now)
    session.machineID = machine
    return session
}

private func machine(_ name: String) -> Hubloo_V1_Machine {
    .with { $0.name = name }
}

@Suite struct NewSessionChoicesTests {
    @Test func listsTheMachinesInTheOrderOfTheSettings() {
        let entries = [
            MachineEntry(id: "mini", name: "Mac mini", transport: .localSocket(path: "/tmp/a")),
            MachineEntry(id: "mbp", name: "MacBook Pro", transport: .localSocket(path: "/tmp/b")),
        ]
        let machines = NewSessionChoices.machines(
            info: ["mbp": machine("MacBook Pro"), "vps": machine("VPS"), "mini": machine(""), "box": machine("Box")],
            entries: entries)
        #expect(machines.map(\.name) == ["Mac mini", "MacBook Pro", "Box", "VPS"])
    }

    @Test func listsTheProjectsOfTheMachine() {
        let sessions = [
            session("a", cwd: "/Users/me/dev/api", createdMinutesAgo: 30),
            session("b", cwd: "/Users/me/dev/landing", createdMinutesAgo: 10),
            session("c", machine: "other", cwd: "/srv/box"),
            session("d", cwd: "/Users/me/old", archived: true),
        ]
        var order = ManualOrder()
        order.projects = ["/Users/me/dev/api", "/Users/me/dev/landing"].map {
            ProjectIndex.key(machineID: "mac", folder: $0)
        }
        let folders = NewSessionChoices.projects(on: "mac", sessions: sessions, order: order, home: "/Users/me")
        #expect(folders.map(\.name) == ["api", "landing"])
        #expect(folders.map(\.detail) == ["~/dev", "~/dev"])
    }

    @Test func listsTheRecentFoldersOutsideTheProjects() {
        let sessions = [
            session("a", cwd: "/Users/me/dev/api", createdMinutesAgo: 30),
            session("b", cwd: "/Users/me/notes", createdMinutesAgo: 10),
            session("c", cwd: "/Users/me/notes/", createdMinutesAgo: 5),
            session("d", machine: "other", cwd: "/srv/box"),
        ]
        var outside = Hubloo_V1_GitState()
        outside.isRepo = false
        var repository = Hubloo_V1_GitState()
        repository.isRepo = true
        repository.root = "/Users/me/dev/api"
        let lookup = ProjectLookup(gitStates: ["a": repository, "b": outside, "c": outside, "d": outside])
        let recents = NewSessionChoices.recents(on: "mac", sessions: sessions, lookup: lookup, home: "/Users/me")
        #expect(recents.map(\.id) == ["/Users/me/notes"])
        #expect(
            NewSessionChoices.projects(on: "mac", sessions: sessions, order: ManualOrder(), lookup: lookup)
                .map(\.name) == ["api"])
    }

    @Test func filtersTheFoldersAccentsAndCaseAside() {
        let folders = [
            FolderChoice(path: "/Users/me/dev/Été", home: "/Users/me"),
            FolderChoice(path: "/srv/api", home: "/Users/me"),
        ]
        #expect(NewSessionChoices.filter(folders, query: "dev ete").map(\.name) == ["Été"])
        #expect(NewSessionChoices.filter(folders, query: " ").count == 2)
    }

    @Test(arguments: [
        ("~", "/Users/me"), ("~/dev/api/", "/Users/me/dev/api"), ("/etc/nginx", "/etc/nginx"), (" /tmp ", "/tmp"),
    ])
    func readsAPastedPath(query: String, expected: String) {
        #expect(NewSessionChoices.typedPath(query, home: "/Users/me") == expected)
    }

    @Test func aSearchIsNotAPath() {
        #expect(NewSessionChoices.typedPath("api", home: "/Users/me") == nil)
    }

    @Test func startsOnTheMachineOfTheLatestSession() {
        let machines = [MachineChoice(id: "mac", name: "Mac"), MachineChoice(id: "mini", name: "Mini")]
        let sessions = [session("a", machine: "mini", createdMinutesAgo: 1), session("b", createdMinutesAgo: 5)]
        #expect(NewSessionChoices.defaultMachine(machines, sessions: sessions) == "mini")
        #expect(NewSessionChoices.defaultMachine(machines, sessions: [session("a", machine: "gone")]) == "mac")
        #expect(NewSessionChoices.defaultMachine([], sessions: sessions) == nil)
    }

    @Test func startsInTheOpenProjectThenTheLatestFolder() {
        let sessions = [
            session("a", cwd: "/a", createdMinutesAgo: 10), session("b", cwd: "/b/", createdMinutesAgo: 1),
            session("c", machine: "mini", cwd: "/c", createdMinutesAgo: 0),
        ]
        #expect(
            NewSessionChoices.defaultFolder(
                on: "mac", openProject: ProjectIndex.key(machineID: "mac", folder: "/a"), sessions: sessions) == "/a")
        #expect(
            NewSessionChoices.defaultFolder(
                on: "mac", openProject: ProjectIndex.key(machineID: "mini", folder: "/c"), sessions: sessions) == "/b")
        #expect(NewSessionChoices.defaultFolder(on: "mac", openProject: nil, sessions: sessions) == "/b")
        #expect(NewSessionChoices.defaultFolder(on: "none", openProject: nil, sessions: sessions) == nil)
    }
}

@MainActor @Suite struct NewSessionModelTests {
    private func ready() -> NewSessionModel {
        let model = NewSessionModel(now: { now })
        model.machineID = "mac"
        model.folder = "/Users/me/dev/api"
        model.text = "  Passe l'auth en middleware \n"
        return model
    }

    @Test func needsAMessageAMachineAndAFolder() {
        let model = ready()
        #expect(model.canSend)
        model.text = " "
        #expect(!model.canSend)
        model.text = "x"
        model.folder = nil
        #expect(!model.canSend)
    }

    @Test func laysTheChoicesOverTheSettings() {
        let model = NewSessionModel()
        var base = AppSettings()
        base.sessions.model = "claude-sonnet-5"
        #expect(model.settings(over: base) == base)
        model.model = "claude-opus-5-5"
        model.effort = "high"
        model.permissionMode = "plan"
        let settings = model.settings(over: base)
        #expect(settings.sessions.model == "claude-opus-5-5")
        #expect(settings.sessions.effort == .high)
        #expect(settings.sessions.permissionMode == .plan)
        model.effort = ""
        #expect(model.settings(over: base).sessions.effort == nil)
    }

    @Test func createsTheSessionWithTheSnapshotOfTheSettings() async throws {
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        let store = await Store.connected(machine: "mac", transport: transport)
        let model = ready()
        model.effort = "max"
        var settings = AppSettings()
        settings.claude.baseURL = "https://proxy.local"

        await model.send(
            in: store, settings: settings,
            builder: SessionSettingsBuilder(secrets: InMemorySecretStore([.anthropicAPIKey: "sk-1"])))

        #expect(model.phase == .created("ses_1"))
        #expect(model.createdSessionID == "ses_1")
        #expect(model.isSent)
        #expect(model.sentText == "Passe l'auth en middleware")
        #expect(model.sentAt == now)
        #expect(model.text.isEmpty)
        let request = try Hubloo_V1_CreateSessionRequest(serializedBytes: try #require(transport.requests.last).body)
        #expect(request.cwd == "/Users/me/dev/api")
        #expect(request.text == "Passe l'auth en middleware")
        #expect(request.settings.effort == "max")
        #expect(request.settings.env["ANTHROPIC_BASE_URL"] == "https://proxy.local")
        #expect(request.settings.env["ANTHROPIC_API_KEY"] == "sk-1")
        await store.disconnect(machine: "mac")
    }

    @Test func aSessionNamingTheModelOfTheConfigStartsWithItsWindow() async throws {
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        let store = await Store.connected(machine: "mac", transport: transport)
        let model = ready()
        let served = ["opus", "sonnet"].enumerated().map { index, id in
            ModelNaming.choice(
                for: Hubloo_V1_Model.with {
                    $0.id = id
                    $0.resolvedID = "claude-\(id)-5-5"
                    $0.family = id
                    $0.version = "5.5"
                    $0.order = Int32(index)
                })
        }
        let config = ModelDefaults(model: "claude-opus-5-5[1m]", effort: "medium")
        func pick(_ choice: ModelPickerChoice) {
            let shown = model.selection(
                over: SessionDefaults(), models: served, defaults: config, defaultsAreCurrent: true)
            model.choose(choice, in: shown)
        }

        pick(.follow(false))
        #expect(model.model == "opus[1m]", "the model the config runs, with the window its config asks for")
        #expect(model.effort == "", "the effort still follows the config of Claude Code")
        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()))

        let request = try Hubloo_V1_CreateSessionRequest(serializedBytes: try #require(transport.requests.last).body)
        #expect(request.settings.model == "opus[1m]")
        #expect(request.settings.effort.isEmpty)
        await store.disconnect(machine: "mac")
    }

    @Test func sendsTheImagesOfTheFirstMessage() async throws {
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        let store = await Store.connected(machine: "mac", transport: transport)
        let model = ready()
        model.text = ""
        #expect(!model.canSend)
        model.attachments.attach([.data(SyntheticImages.jpeg(width: 64, height: 48))])
        #expect(model.canSend, "an image being prepared can be sent")

        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()))

        #expect(model.phase == .created("ses_1"))
        #expect(model.attachments.images.isEmpty)
        let request = try Hubloo_V1_CreateSessionRequest(serializedBytes: try #require(transport.requests.last).body)
        #expect(request.text.isEmpty)
        #expect(request.images.map(\.mediaType) == ["image/jpeg"])
        await store.disconnect(machine: "mac")
    }

    @Test func givesTheImagesBackAndSaysWhenOneWasRefused() async {
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", failWith: MessageImage.refusedCode, status: 400)
        let store = await Store.connected(machine: "mac", transport: transport)
        let model = ready()
        model.attachments.attach([.data(SyntheticImages.jpeg(width: 64, height: 48))])

        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()))

        #expect(model.phase == .failed)
        #expect(model.failure == .imageRefused)
        #expect(model.attachments.images.count == 1)
        #expect(model.text == "Passe l'auth en middleware")
        model.reset()
        #expect(model.attachments.images.isEmpty)
        #expect(model.failure == nil)
        await store.disconnect(machine: "mac")
    }

    @Test func putsTheMessageBackWhenTheServiceRefuses() async {
        let store = await Store.connected(machine: "mac", transport: FakeTransport())
        let model = ready()

        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()))

        #expect(model.phase == .failed)
        #expect(model.text == "Passe l'auth en middleware")
        #expect(model.sentText == nil)
        #expect(model.canSend)
        await store.disconnect(machine: "mac")
    }

    @Test func givesUpOnAServiceThatDoesNotAnswer() async {
        let store = Store()
        await store.connect(
            machine: "mac", client: ServiceClient(transport: SilentTransport()), transport: OfflineStreamTransport())
        let model = NewSessionModel(timeout: .milliseconds(50), now: { now })
        model.machineID = "mac"
        model.folder = "/Users/me/dev/api"
        model.text = "Bonjour"

        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()))

        #expect(model.phase == .failed)
        #expect(model.text == "Bonjour")
        #expect(!model.isSent)
        await store.disconnect(machine: "mac")
    }

    @Test func retriesAnUnansweredMessageWithItsIdentifier() async {
        let transport = SlowFirstTransport(hanging: 1)
        let store = Store()
        await store.connect(
            machine: "mac", client: ServiceClient(transport: transport), transport: OfflineStreamTransport())
        let ids = Mutex(0)
        let model = NewSessionModel(
            timeout: .milliseconds(50), now: { now },
            makeID: {
                ids.withLock { count in
                    count += 1
                    return "msg_\(count)"
                }
            })
        model.machineID = "mac"
        model.folder = "/Users/me/dev/api"
        model.text = "Bonjour"
        let builder = SessionSettingsBuilder(secrets: InMemorySecretStore())

        await model.send(in: store, settings: AppSettings(), builder: builder)
        #expect(model.phase == .failed)
        // The second attempt is answered: a main actor kept busy by other suites never makes it
        // time out.
        model.timeout = .seconds(30)
        await model.send(in: store, settings: AppSettings(), builder: builder)

        #expect(model.phase == .created("ses_1"))
        #expect(transport.clientMessageIDs == ["msg_1", "msg_1"])
        await store.disconnect(machine: "mac")
    }

    @Test func givesAnotherMessageAnotherIdentifier() async {
        let transport = SlowFirstTransport(hanging: 1)
        let store = Store()
        await store.connect(
            machine: "mac", client: ServiceClient(transport: transport), transport: OfflineStreamTransport())
        let ids = Mutex(0)
        let model = NewSessionModel(
            timeout: .milliseconds(50), now: { now },
            makeID: {
                ids.withLock { count in
                    count += 1
                    return "msg_\(count)"
                }
            })
        model.machineID = "mac"
        model.folder = "/Users/me/dev/api"
        model.text = "Bonjour"
        let builder = SessionSettingsBuilder(secrets: InMemorySecretStore())

        await model.send(in: store, settings: AppSettings(), builder: builder)
        model.text = "Bonsoir"
        await model.send(in: store, settings: AppSettings(), builder: builder)

        #expect(transport.clientMessageIDs == ["msg_1", "msg_2"])
        await store.disconnect(machine: "mac")
    }

    @Test func resetsForTheNextSessionKeepingTheLocation() {
        let model = ready()
        model.model = "claude-opus-5-5"
        model.reset()
        #expect(model.text.isEmpty)
        #expect(model.model == nil)
        #expect(model.phase == .composing)
        #expect(model.machineID == "mac")
        #expect(model.folder == "/Users/me/dev/api")
    }
}
