import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import NewSession

private let now = Date(timeIntervalSince1970: 1_000_000)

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
        order.projects = ["/Users/me/dev/api", "/Users/me/dev/landing"]
        let folders = NewSessionChoices.projects(on: "mac", sessions: sessions, order: order, home: "/Users/me")
        #expect(folders.map(\.name) == ["api", "landing"])
        #expect(folders.map(\.detail) == ["~/dev", "~/dev"])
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
        #expect(NewSessionChoices.defaultFolder(on: "mac", openProject: "/p", sessions: sessions) == "/p")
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
