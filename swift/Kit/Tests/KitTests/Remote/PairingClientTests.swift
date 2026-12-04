import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import Kit

@Suite(.timeLimit(.minutes(1))) struct PairingClientTests {
    let vectors: RemoteVectors
    let code: Hubloo_V1_PairingCode

    init() throws {
        vectors = try RemoteVectors.load()
        code = try Hubloo_V1_PairingCode(text: vectors.pairing.code)
    }

    @Test func pairsTheKeyOfThePersonWithTheProofOfTheCode() async throws {
        let person = try vectors.person.personKey
        let fake = FakeHTTPTransport()
        fake.on("POST", "/v1/pair", answer: try answer())
        let presented = Mutex<String?>(nil)
        let client = PairingClient(
            keys: InMemoryUserKey(current: person), deviceName: "MacBook Pro",
            connect: { _, key in
                presented.withLock { $0 = key.keyID }
                return fake
            }, proveStream: Self.noStream)

        let paired = try await client.pair(code, displayName: "Antoine")

        #expect(presented.withLock { $0 } == person.keyID)
        let request = try #require(fake.requests.first)
        #expect(request.headers["Signature"] == nil)
        let pair = try Hubloo_V1_PairRequest(serializedBytes: request.body)
        #expect(pair.codeID == vectors.pairing.codeID)
        #expect(pair.publicKey == person.publicKeyDER)
        #expect(pair.deviceName == "MacBook Pro")
        #expect(pair.displayName == "Antoine")
        #expect(pair.proof == (try bytes(vectors.pairing.proof)))
        #expect(paired.user.name == "antoine")
        #expect(paired.machine.id == vectors.machineID)
        #expect(
            paired.entry
                == MachineEntry(
                    id: vectors.machineID, name: "Turing",
                    transport: .network(
                        NetworkMachine(
                            address: vectors.pairing.address, mode: .mtls, serverKeyID: vectors.pairing.serverKeyID,
                            userID: "usr_01")), importOffered: true))
    }

    @Test func makesTheKeyOfThePersonOnFirstUse() async throws {
        let keys = InMemoryUserKey()
        let fake = FakeHTTPTransport()
        fake.on("POST", "/v1/pair", answer: try answer())
        let client = PairingClient(keys: keys, deviceName: "Mac", connect: { _, _ in fake }, proveStream: Self.noStream)

        _ = try await client.pair(code)

        let key = try #require(await keys.existingKey())
        let pair = try Hubloo_V1_PairRequest(serializedBytes: try #require(fake.requests.first).body)
        #expect(pair.publicKey == key.publicKeyDER)
        #expect(pair.displayName.isEmpty, "no display name unless one is given")
        #expect(
            pair.proof
                == RemoteProof.pairing(
                    secret: code.secret, codeID: code.codeID, serverKeyID: code.serverKeyID, personKeyID: key.keyID))
    }

    @Test func refusesAMachineThatDoesNotHoldTheKeyOfTheCode() async throws {
        var other = try answer()
        other.machine.keys.signingPublicKey = P256.Signing.PrivateKey().publicKey.derRepresentation
        var unsealed = try answer()
        unsealed.machine.keys.sealingKeySignature = Data(repeating: 0, count: 64)
        var keyless = try answer()
        keyless.machine.clearKeys()

        for (response, error) in [
            (other, RemoteMachineError.serverKeyMismatch), (unsealed, .invalidServerKeys),
            (keyless, .invalidServerKeys),
        ] {
            let fake = FakeHTTPTransport()
            fake.on("POST", "/v1/pair", answer: response)
            let client = PairingClient(
                keys: InMemoryUserKey(), deviceName: "Mac", connect: { _, _ in fake }, proveStream: Self.noStream)

            await #expect(throws: error) { try await client.pair(code) }
        }
    }

    @Test func throwsWhatTheMachineAnswers() async throws {
        let client = PairingClient(
            keys: InMemoryUserKey(), deviceName: "Mac", connect: { _, _ in FakeHTTPTransport() },
            proveStream: Self.noStream)

        await #expect(throws: APIError(status: 404, code: "NOT_FOUND", message: "")) { try await client.pair(code) }
    }

    @Test func pairsOverMutualTLSPresentingTheKeyBeingPaired() async throws {
        let person = try vectors.person.personKey
        let seen = Mutex<(ServerSide.Request, String?)?>(nil)
        let response = try answer()
        let server = try await LocalTLSServer(signingKey: try vectors.server.signingKey) { side in
            let request = try await side.readRequest()
            seen.withLock { $0 = (request, side.clientKeyID) }
            try await side.respond(response)
        }
        defer { server.stop() }
        let channel = server.channel(serverKeyID: code.serverKeyID)
        let client = PairingClient(
            keys: InMemoryUserKey(current: person), deviceName: "Mac",
            connect: { _, key in UnsignedTransport(channel: channel, key: key) }, proveStream: Self.noStream)

        let paired = try await client.pair(code)

        #expect(paired.machine.id == vectors.machineID)
        let (request, clientKeyID) = try #require(seen.withLock { $0 })
        #expect(clientKeyID == person.keyID)
        #expect(request.method == "POST")
        #expect(request.target == "/v1/pair")
        #expect(request.headers["signature"] == nil)
        #expect(try Hubloo_V1_PairRequest(serializedBytes: request.body).proof == (try bytes(vectors.pairing.proof)))
    }

    @Test func provesTheStreamOfAMachineBehindCloudflareBeforeKeepingIt() async throws {
        var behindCloudflare = code
        behindCloudflare.mode = .cloudflare
        behindCloudflare.address = "https://hubloo.example.com"
        let person = try vectors.person.personKey
        let fake = FakeHTTPTransport()
        fake.on("POST", "/v1/pair", answer: try answer())
        let proved = Mutex<[String]>([])
        let client = PairingClient(
            keys: InMemoryUserKey(current: person), deviceName: "Mac", connect: { _, _ in fake },
            proveStream: { machine, machineID, key in
                proved.withLock { $0.append("\(machine.address) \(machine.userID) \(machineID) \(key.keyID)") }
            })

        let paired = try await client.pair(behindCloudflare)

        #expect(proved.withLock { $0 } == ["https://hubloo.example.com usr_01 \(vectors.machineID) \(person.keyID)"])
        guard case .network(let machine) = paired.entry.transport else {
            Issue.record("the machine is not reached through the network")
            return
        }
        #expect(machine.mode == .cloudflare)
        _ = try await PairingClient(
            keys: InMemoryUserKey(current: person), deviceName: "Mac", connect: { _, _ in fake },
            proveStream: { _, _, _ in Issue.record("a machine reached in mtls was proven by a stream") }
        ).pair(code)
    }

    @Test func aMachineBehindCloudflareWhoseStreamDoesNotProveItIsNotKept() async throws {
        var behindCloudflare = code
        behindCloudflare.mode = .cloudflare
        let fake = FakeHTTPTransport()
        fake.on("POST", "/v1/pair", answer: try answer())
        let client = PairingClient(
            keys: InMemoryUserKey(), deviceName: "Mac", connect: { _, _ in fake },
            proveStream: { _, _, _ in throw RemoteMachineError.serverProofMismatch })

        await #expect(throws: RemoteMachineError.serverProofMismatch) { try await client.pair(behindCloudflare) }
    }

    @Test func aFakeBuildsAMachinePaired() throws {
        let entry = MachineEntry(id: vectors.machineID, name: "Turing", transport: .localSocket(path: "/tmp/h.sock"))

        let paired = PairedMachine(user: try answer().user, machine: try answer().machine, entry: entry)

        #expect(paired.user.name == "antoine")
        #expect(paired.machine.id == vectors.machineID)
        #expect(paired.entry == entry)
    }

    /// noStream stands for the stream of a machine reached in mtls, which pairing never opens.
    private static let noStream: PairingClient.ProveStream = { _, _, _ in }

    /// answer is what the machine of the vectors answers a pairing.
    private func answer() throws -> Hubloo_V1_PairResponse {
        var response = Hubloo_V1_PairResponse()
        response.user.id = "usr_01"
        response.user.name = "antoine"
        response.machine.id = vectors.machineID
        response.machine.name = "Turing"
        response.machine.keys = try vectors.server.keys
        return response
    }
}
