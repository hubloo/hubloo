import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Synchronization
import Testing

@testable import NewSession

private let now = Date(timeIntervalSince1970: 1_000_000)

/// SlowFirstTransport lets its first creations of a session hang, as a service that took them but
/// never answered, then creates the session; it records the identifier of every message. It is the
/// socket of a service without keys.
private final class SlowFirstTransport: LocalTransport {
    private let state = Mutex<(hanging: Int, ids: [String])>((0, []))

    init(hanging: Int) {
        state.withLock { $0.hanging = hanging }
    }

    var clientMessageIDs: [String] { state.withLock { $0.ids } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.path == "/v1/machine" {
            return HTTPResponse(status: 200, body: try Hubloo_V1_GetMachineResponse().serializedData())
        }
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
        answersMachine(transport)
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        let model = ready()
        model.effort = "max"
        var settings = AppSettings()
        settings.claude.baseURL = "https://proxy.local"

        var created: [String] = []
        await model.send(
            in: store, settings: settings,
            builder: SessionSettingsBuilder(secrets: InMemorySecretStore([.anthropicAPIKey: "sk-1"])),
            pins: NoPinnedKeys()
        ) { machineID, folder in created.append("\(machineID) \(folder)") }

        #expect(model.phase == .created("ses_1"))
        #expect(created == ["mac /Users/me/dev/api"], "the folder of a new chat goes into the list")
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
        #expect(request.settings.env["ANTHROPIC_API_KEY"] == "sk-1", "in clear to a service without keys on the socket")
        #expect(request.settings.sealedSecrets.isEmpty)
        await store.disconnect(machine: "mac")
    }

    @Test func aSessionNamingTheModelOfTheConfigStartsWithItsWindow() async throws {
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        answersMachine(transport)
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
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
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()),
            pins: NoPinnedKeys())

        let request = try Hubloo_V1_CreateSessionRequest(serializedBytes: try #require(transport.requests.last).body)
        #expect(request.settings.model == "opus[1m]")
        #expect(request.settings.effort.isEmpty)
        await store.disconnect(machine: "mac")
    }

    @Test func sendsTheImagesOfTheFirstMessage() async throws {
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        answersMachine(transport)
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        let model = ready()
        model.text = ""
        #expect(!model.canSend)
        model.attachments.attach([.data(SyntheticImages.jpeg(width: 64, height: 48))])
        #expect(model.canSend, "an image being prepared can be sent")

        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()),
            pins: NoPinnedKeys())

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
        answersMachine(transport)
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        let model = ready()
        model.attachments.attach([.data(SyntheticImages.jpeg(width: 64, height: 48))])

        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()),
            pins: NoPinnedKeys())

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
        let transport = FakeTransport()
        answersMachine(transport)
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        let model = ready()
        var created = 0

        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()),
            pins: NoPinnedKeys()
        ) { _, _ in created += 1 }

        #expect(model.phase == .failed)
        #expect(created == 0, "a refused chat brings no folder")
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
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()),
            pins: NoPinnedKeys())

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

        await model.send(in: store, settings: AppSettings(), builder: builder, pins: NoPinnedKeys())
        #expect(model.phase == .failed)
        // The second attempt is answered: a main actor kept busy by other suites never makes it
        // time out.
        model.timeout = .seconds(30)
        await model.send(in: store, settings: AppSettings(), builder: builder, pins: NoPinnedKeys())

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

        await model.send(in: store, settings: AppSettings(), builder: builder, pins: NoPinnedKeys())
        model.text = "Bonsoir"
        await model.send(in: store, settings: AppSettings(), builder: builder, pins: NoPinnedKeys())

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
