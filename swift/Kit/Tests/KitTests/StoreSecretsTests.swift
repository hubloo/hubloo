import CryptoKit
import Foundation
import Testing

@testable import Kit

/// LocalHTTPTransport carries the requests of a FakeHTTPTransport as the socket of a service of this
/// Mac does.
private struct LocalHTTPTransport: LocalTransport {
    let fake: FakeHTTPTransport

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await fake.send(request)
    }
}

/// How the settings of a session go to its machine (docs/remote.md, Sealed secrets), against the keys
/// of the shared vectors.
@MainActor @Suite struct StoreSecretsTests {
    let vectors: RemoteVectors
    let http = FakeHTTPTransport()
    let snapshot = SessionSettingsBuilder.build(
        from: AppSettings(), secrets: SessionSecrets(anthropicAPIKey: "sk", gitHubToken: "gho"))

    init() throws {
        vectors = try RemoteVectors.load()
    }

    private func machine(id: String = "mch_1", keys withKeys: Bool = true) throws -> Hubloo_V1_Machine {
        let keys = try vectors.server.keys
        return .with {
            $0.id = id
            $0.name = "Studio"
            if withKeys { $0.keys = keys }
        }
    }

    /// answers makes the service answer machine to GET /v1/machine.
    private func answers(_ machine: Hubloo_V1_Machine) {
        http.on("GET", "/v1/machine", answer: Hubloo_V1_GetMachineResponse.with { $0.machine = machine })
    }

    private func store(local: Bool) async -> Store {
        let store = Store()
        let transport: any Transport = local ? LocalHTTPTransport(fake: http) : http
        await store.connect(
            machine: "mch_1", client: ServiceClient(transport: transport), transport: FakeStreamTransport())
        return store
    }

    @Test func tellsAMachineReachedThroughASocketOfThisMac() async {
        let local = await store(local: true)
        let network = await store(local: false)

        #expect(local.reachesLocally("mch_1"))
        #expect(!network.reachesLocally("mch_1"))
        #expect(!local.reachesLocally("mch_other"))
        let socket: any Transport = UnixSocketTransport(path: "/tmp/x.sock")
        #expect(socket is any LocalTransport, "the socket of a service of this Mac")
        await local.disconnect(machine: "mch_1")
        await network.disconnect(machine: "mch_1")
    }

    @Test func sealsForTheKeysOfTheHello() async throws {
        let store = await store(local: false)
        let machine = try self.machine()
        store.apply(.hello(.with { $0.machine = machine }), from: "mch_1")

        let prepared = try await store.prepare(snapshot, for: "mch_1", pinnedKeyID: vectors.server.signingKeyID)

        #expect(prepared.isSealed)
        #expect(prepared.machineID == "mch_1")
        #expect(prepared.message.env.isEmpty, "no secret in clear")
        #expect(prepared.message.credentials.isEmpty)
        #expect(!prepared.description.contains("sk"), "no secret in its description")
        #expect(http.requests.isEmpty, "the keys of the Hello need no request")
        await store.disconnect(machine: "mch_1")
    }

    @Test func asksAMachineThatHasNotSaidHelloForItsKeys() async throws {
        answers(try machine())
        let store = await store(local: true)

        let prepared = try await store.prepare(snapshot, for: "mch_1", pinnedKeyID: vectors.server.signingKeyID)

        #expect(prepared.isSealed, "sealed on the socket too")
        #expect(http.requests.map(\.path) == ["/v1/machine"])
        await store.disconnect(machine: "mch_1")
    }

    @Test func sendsNothingToAMachineWhoseKeyIsNotThePinnedOne() async throws {
        answers(try machine())
        let store = await store(local: true)

        for pinned in [vectors.person.keyID, nil] {
            await #expect(throws: RemoteMachineError.serverKeyMismatch) {
                try await store.prepare(snapshot, for: "mch_1", pinnedKeyID: pinned)
            }
        }
        await store.disconnect(machine: "mch_1")
    }

    @Test func sendsNothingForASealingKeyTheSigningKeyDoesNotVouchFor() async throws {
        var machine = try machine()
        machine.keys.sealingPublicKey = P256.KeyAgreement.PrivateKey().publicKey.derRepresentation
        answers(machine)
        let store = await store(local: false)

        await #expect(throws: RemoteMachineError.invalidServerKeys) {
            try await store.prepare(snapshot, for: "mch_1", pinnedKeyID: vectors.server.signingKeyID)
        }
        await store.disconnect(machine: "mch_1")
    }

    @Test func refusesAServiceThatAnswersAsAnotherMachine() async throws {
        answers(try machine(id: "x"))
        let store = await store(local: true)

        await #expect(throws: RemoteMachineError.serverKeyMismatch) {
            try await store.prepare(snapshot, for: "mch_1", pinnedKeyID: vectors.server.signingKeyID)
        }
        await store.disconnect(machine: "mch_1")
    }

    @Test func sendsInClearOnlyToAServiceWithoutKeysOnTheSocket() async throws {
        answers(try machine(keys: false))
        let local = await store(local: true)

        let prepared = try await local.prepare(snapshot, for: "mch_1", pinnedKeyID: nil)

        #expect(prepared.snapshot == snapshot)
        await local.disconnect(machine: "mch_1")
        let network = await store(local: false)
        await #expect(throws: RemoteMachineError.invalidServerKeys) {
            try await network.prepare(snapshot, for: "mch_1", pinnedKeyID: vectors.server.signingKeyID)
        }
        await network.disconnect(machine: "mch_1")
    }

    @Test func refusesAMachineItDoesNotFollow() async {
        await #expect(throws: StoreError.unknownMachine("mch_9")) {
            try await Store().prepare(snapshot, for: "mch_9", pinnedKeyID: nil)
        }
    }
}
