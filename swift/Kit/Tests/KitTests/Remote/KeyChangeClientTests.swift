import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import Kit

@Suite struct KeyChangeClientTests {
    @Test func addsTheNewKeyEverywhereThenRevokesTheOldOne() async throws {
        let old = PersonKey.generate()
        let keys = InMemoryUserKey(current: old)
        let machines = FakeMachines(["mch_1": [old], "mch_2": [old]])

        let client = KeyChangeClient(keys: keys, makeTransport: machines.transport)

        let change = try await client.run(on: settings("mch_1", "mch_2"))

        #expect(change == .done)
        let new = await keys.key()
        #expect(new != old)
        #expect(await keys.heldKeys() == [new])
        #expect(machines.keys(of: "mch_1") == [new.keyID])
        #expect(machines.keys(of: "mch_2") == [new.keyID])
        #expect(machines.proofsChecked == 2)
    }

    @Test func keepsTheOldKeyWhileAMachineLacksTheNewOne() async throws {
        let old = PersonKey.generate()
        let keys = InMemoryUserKey(current: old)
        let machines = FakeMachines(["mch_1": [old], "mch_2": [old]])
        machines.setReachable("mch_2", false)
        let client = KeyChangeClient(keys: keys, makeTransport: machines.transport)

        let change = try await client.run(on: settings("mch_1", "mch_2", "mch_local"))

        #expect(change == .pending(machineIDs: ["mch_2"]))
        let new = await keys.key()
        #expect(await keys.heldKeys() == [new, old])
        #expect(machines.keys(of: "mch_1") == [old.keyID, new.keyID])

        machines.setReachable("mch_2", true)
        #expect(try await client.run(on: settings("mch_1", "mch_2")) == .done)
        #expect(await keys.key() == new)
        #expect(machines.keys(of: "mch_1") == [new.keyID])
        #expect(machines.keys(of: "mch_2") == [new.keyID])
    }

    @Test func goesOnAfterARevocationThatDidNotReachEveryMachine() async throws {
        let old = PersonKey.generate()
        let keys = InMemoryUserKey(current: old)
        let machines = FakeMachines(["mch_1": [old], "mch_2": [old]])
        machines.failRevocations(of: "mch_2")
        let client = KeyChangeClient(keys: keys, makeTransport: machines.transport)

        #expect(try await client.run(on: settings("mch_1", "mch_2")) == .pending(machineIDs: ["mch_2"]))
        let new = await keys.key()
        #expect(machines.keys(of: "mch_1") == [new.keyID])
        #expect(await keys.heldKeys() == [new, old])

        machines.failRevocations(of: nil)
        #expect(try await client.run(on: settings("mch_1", "mch_2")) == .done)
        #expect(machines.keys(of: "mch_2") == [new.keyID])
        #expect(await keys.heldKeys() == [new])
    }

    @Test func leavesAMachineThisVersionCannotReadWithTheOldKey() async throws {
        let old = PersonKey.generate()
        let keys = InMemoryUserKey(current: old)
        let machines = FakeMachines(["mch_1": [old]])
        var settings = settings("mch_1")
        let json = #"""
            {"version":1,"value":[
              {"id":"mch_1","name":"mch_1","transport":{"network":{"address":"https://mch_1.example","mode":"cloudflare","serverKeyID":"k","userID":"usr_mch_1","gate":"open"}}},
              {"id":"mch_9","name":"Edge","transport":{"network":{"address":"https://edge.example","mode":"cloudflare","serverKeyID":"k","userID":"u","gate":"cloudflareAccess"}}}
            ]}
            """#
        try SettingsCodec.decode(.machines, from: Data(json.utf8), into: &settings)
        let client = KeyChangeClient(keys: keys, makeTransport: machines.transport)

        let change = try await client.run(on: settings)

        #expect(change == .pending(machineIDs: ["mch_9"]))
        let new = await keys.key()
        #expect(machines.keys(of: "mch_1") == [old.keyID, new.keyID])
        #expect(await keys.heldKeys() == [new, old])
        #expect(try await client.run(on: settings) == .pending(machineIDs: ["mch_9"]))
        #expect(machines.keys(of: "mch_1") == [old.keyID, new.keyID])
    }

    @Test func movesEveryMachineOffEveryKeyTheDevicesMade() async throws {
        let mine = PersonKey.generate()
        let synced = PersonKey.generate()
        let keys = InMemoryUserKey(current: mine, others: [synced])
        let machines = FakeMachines(["mch_1": [mine], "mch_2": [synced]])
        let client = KeyChangeClient(keys: keys, makeTransport: machines.transport)

        let change = try await client.run(on: settings("mch_1", "mch_2"))

        #expect(change == .done)
        let new = await keys.key()
        #expect(machines.keys(of: "mch_1") == [new.keyID])
        #expect(machines.keys(of: "mch_2") == [new.keyID])
        #expect(await keys.heldKeys() == [new])
    }

    @Test func keepsAKeyAnotherDeviceMadeDuringTheChange() async throws {
        let old = PersonKey.generate()
        let synced = PersonKey.generate()
        let keys = InMemoryUserKey(current: old)
        let machines = FakeMachines(["mch_1": [old]])
        let client = KeyChangeClient(keys: keys) { machineID, machine, key in
            SyncingTransport(inner: machines.transport(machineID, machine, key)) { await keys.hold(synced) }
        }

        let change = try await client.run(on: settings("mch_1"))

        #expect(change == .done)
        let new = await keys.key()
        #expect(machines.keys(of: "mch_1") == [new.keyID])
        #expect(await keys.heldKeys() == [new, synced])
    }

    @Test func withoutAKeyThereIsNothingToChange() async {
        let client = KeyChangeClient(keys: InMemoryUserKey(), makeTransport: FakeMachines([:]).transport)

        await #expect(throws: RemoteMachineError.noPersonKey) { try await client.run(on: settings("mch_1")) }
    }

    private func settings(_ ids: String...) -> AppSettings {
        var settings = AppSettings()
        settings.machines = ids.map { id in
            id == "mch_local"
                ? MachineEntry(id: id, name: id, transport: .localSocket(path: "/tmp/h.sock"))
                : MachineEntry(
                    id: id, name: id,
                    transport: .network(
                        NetworkMachine(
                            address: "https://\(id).example", mode: .cloudflare, serverKeyID: "k", userID: "usr_\(id)"))
                )
        }
        return settings
    }
}

/// SyncingTransport runs sync before the first revocation it sends, as the keychain bringing a key
/// another device made while a change of key runs.
private struct SyncingTransport: Transport {
    let inner: any Transport
    let sync: @Sendable () async -> Void

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.method == "DELETE" { await sync() }
        return try await inner.send(request)
    }
}

/// FakeMachines are machines that keep the keys of one person, usr_ then the id of the machine, as the
/// service does: each request is answered for the key that makes its transport, 401 for a key the
/// machine does not know.
private final class FakeMachines: Sendable {
    private struct State {
        var keys: [String: [String]]
        var unreachable: Set<String> = []
        var failingRevocations: String?
        var proofsChecked = 0
    }

    private let state: Mutex<State>

    init(_ keys: [String: [PersonKey]]) {
        state = Mutex(State(keys: keys.mapValues { $0.map(\.keyID) }))
    }

    var proofsChecked: Int { state.withLock { $0.proofsChecked } }

    func keys(of machineID: String) -> [String] { state.withLock { $0.keys[machineID, default: []] } }

    func setReachable(_ machineID: String, _ reachable: Bool) {
        state.withLock { state in
            if reachable {
                state.unreachable.remove(machineID)
            } else {
                state.unreachable.insert(machineID)
            }
        }
    }

    func failRevocations(of machineID: String?) { state.withLock { $0.failingRevocations = machineID } }

    var transport: KeyChangeClient.MakeTransport {
        { machineID, _, key in Machine(machines: self, machineID: machineID, key: key) }
    }

    private struct Machine: Transport {
        let machines: FakeMachines
        let machineID: String
        let key: PersonKey

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            try machines.state.withLock { state in
                guard !state.unreachable.contains(machineID) else { throw URLError(.cannotConnectToHost) }
                let registered = state.keys[machineID, default: []]
                guard registered.contains(key.keyID) else { return HTTPResponse(status: 401) }
                switch (request.method, request.path) {
                case ("GET", "/v1/keys"):
                    var response = Hubloo_V1_ListKeysResponse()
                    response.keys = registered.map { keyID in Hubloo_V1_UserKey.with { $0.keyID = keyID } }
                    return HTTPResponse(status: 200, body: try response.serializedData())
                case ("POST", "/v1/keys"):
                    let add = try Hubloo_V1_AddKeyRequest(serializedBytes: request.body)
                    let newKey = try P256.Signing.PublicKey(derRepresentation: add.publicKey)
                    let keyID = try KeyID.of(publicKeyDER: add.publicKey)
                    guard
                        newKey.isValidSignature(
                            add.proof,
                            of: RemoteProof.addKeyMessage(
                                machineID: machineID, userID: "usr_" + machineID, keyID: keyID))
                    else { return HTTPResponse(status: 400) }
                    state.proofsChecked += 1
                    state.keys[machineID, default: []].append(keyID)
                    return HTTPResponse(status: 200, body: try Hubloo_V1_AddKeyResponse().serializedData())
                case ("DELETE", let path) where path.hasPrefix("/v1/keys/"):
                    guard state.failingRevocations != machineID else { return HTTPResponse(status: 503) }
                    let keyID = String(path.dropFirst("/v1/keys/".count))
                    guard registered.contains(keyID) else { return HTTPResponse(status: 404) }
                    state.keys[machineID]?.removeAll { $0 == keyID }
                    return HTTPResponse(status: 200, body: try Hubloo_V1_RevokeKeyResponse().serializedData())
                default:
                    return HTTPResponse(status: 404)
                }
            }
        }
    }
}
