import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import NewSession

private let now = Date(timeIntervalSince1970: 1_000_000)

/// Pins are the keys the machines of a test must hold, by machine id, as the connections of the
/// machines tell them.
private struct Pins: PinnedKeys {
    let keys: [String: String]

    init(_ keys: [String: String] = [:]) {
        self.keys = keys
    }

    func pinnedKeyID(of machineID: String) -> String? { keys[machineID] }
}

/// The secrets of the settings of a new session, on their way to its machine (docs/remote.md,
/// Sealed secrets).
@MainActor @Suite struct NewSessionSecretsTests {
    private func ready() -> NewSessionModel {
        let model = NewSessionModel(now: { now })
        model.machineID = "mac"
        model.folder = "/Users/alanturing/dev/api"
        model.text = "Passe l'auth en middleware"
        return model
    }

    private let secrets = InMemorySecretStore([.anthropicAPIKey: "sk-1", .gitHubToken: "gho_1"])

    private func creations(_ transport: FakeTransport) -> [Hubloo_V1_CreateSessionRequest] {
        transport.requests.filter { $0.path == "/v1/sessions" }.compactMap {
            try? Hubloo_V1_CreateSessionRequest(serializedBytes: $0.body)
        }
    }

    private func send(_ model: NewSessionModel, in store: Store, pins: Pins) async {
        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: secrets), pins: pins)
    }

    @Test func sealsTheSecretsForTheKeyTheMachineMustHold() async throws {
        let service = try ServiceKeys.vectors()
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        answersMachine(transport, keys: service.keys)
        let store = await Store.connected(machine: "mac", transport: transport)
        let model = ready()
        model.effort = "high"

        await send(model, in: store, pins: Pins(["mac": service.keyID]))

        #expect(model.phase == .created("ses_1"))
        let request = try #require(creations(transport).last)
        #expect(request.settings.env.isEmpty, "no secret in clear")
        #expect(request.settings.credentials.isEmpty)
        #expect(request.settings.effort == "high")
        let opened = try service.open(request.settings.sealedSecrets)
        #expect(opened.env["ANTHROPIC_API_KEY"] == "sk-1")
        #expect(opened.credentials["github"] == "gho_1")
        await store.disconnect(machine: "mac")
    }

    @Test func sealsForThisMacToo() async throws {
        let service = try ServiceKeys.vectors()
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        answersMachine(transport, keys: service.keys)
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        let model = ready()

        await send(model, in: store, pins: Pins(["mac": service.keyID]))

        #expect(model.phase == .created("ses_1"))
        let request = try #require(creations(transport).last)
        #expect(request.settings.env.isEmpty, "sealed on the socket too")
        #expect(try service.open(request.settings.sealedSecrets).env["ANTHROPIC_API_KEY"] == "sk-1")
        await store.disconnect(machine: "mac")
    }

    @Test func sendsNothingToAMachineWhoseKeyIsNotTheOnePinned() async throws {
        let service = try ServiceKeys.vectors()
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        answersMachine(transport, keys: try ServiceKeys.generated().keys)
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        let model = ready()

        await send(model, in: store, pins: Pins(["mac": service.keyID]))

        #expect(model.phase == .failed)
        #expect(model.failure == .keysUnproven)
        #expect(model.text == "Passe l'auth en middleware")
        #expect(creations(transport).isEmpty)

        await send(model, in: store, pins: Pins())

        #expect(model.failure == .keysUnproven, "keys given, none pinned yet")
        #expect(creations(transport).isEmpty)
        await store.disconnect(machine: "mac")
    }

    @Test func sendsNothingWhenTheSigningKeyDoesNotVouchForTheSealingKey() async throws {
        let service = try ServiceKeys.vectors()
        var keys = service.keys
        keys.sealingPublicKey = try ServiceKeys.generated().keys.sealingPublicKey
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        answersMachine(transport, keys: keys)
        let store = await Store.connected(machine: "mac", transport: transport)
        let model = ready()

        await send(model, in: store, pins: Pins(["mac": service.keyID]))

        #expect(model.failure == .keysUnproven)
        #expect(creations(transport).isEmpty)
        await store.disconnect(machine: "mac")
    }

    @Test func sendsNoSecretInClearOverTheNetwork() async throws {
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        answersMachine(transport)
        let store = await Store.connected(machine: "mac", transport: transport)
        let model = ready()

        await send(model, in: store, pins: Pins(["mac": "pinned"]))

        #expect(model.failure == .keysUnproven, "a machine of the network without keys gets nothing")
        #expect(creations(transport).isEmpty)
        await store.disconnect(machine: "mac")
    }

    @Test func startsNothingOnAMachineNotConnected() {
        let model = ready()
        #expect(model.canSend)
        model.isMachineConnected = false
        #expect(!model.canSend)
    }

    @Test func saysWhenTheKeysOfTheMachineFailTheirChecks() {
        #expect(SendFailure(RemoteMachineError.serverKeyMismatch) == .keysUnproven)
        #expect(SendFailure(RemoteMachineError.invalidServerKeys) == .keysUnproven)
        #expect(SendFailure(RemoteMachineError.noPersonKey) == .notSent)
        #expect(!SendFailure.keysUnproven.text.isEmpty)
    }
}
