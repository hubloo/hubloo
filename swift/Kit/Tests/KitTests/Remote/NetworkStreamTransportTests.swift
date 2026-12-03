import CryptoKit
import Foundation
import Network
import Synchronization
import Testing

@testable import Kit

/// The stream of a machine against a TLS server of the test that stands in for a service in mtls: the
/// signed upgrade, its challenge and the proof of the Hello.
@Suite(.timeLimit(.minutes(1))) struct NetworkStreamTransportTests {
    let vectors: RemoteVectors
    let serverKey: P256.Signing.PrivateKey
    let person: PersonKey

    init() throws {
        vectors = try RemoteVectors.load()
        serverKey = try vectors.server.signingKey
        person = try vectors.person.personKey
    }

    @Test func opensTheStreamOnceItsHelloProvesThePinnedKey() async throws {
        let challenges = Challenges()
        let server = try await streamServer(challenges: challenges) { challenge in
            try serverKey.signature(
                for: RemoteProof.helloMessage(challenge: challenge, machineID: vectors.machineID)
            ).rawRepresentation
        }
        defer { server.stop() }

        let connection = try await NetworkStreamTransport.connect(
            on: server.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
            keys: .only(person), streamPath: "/v1/stream")
        defer { connection.close() }

        guard case .hello(let hello) = try Hubloo_V1_ServerFrame(serializedBytes: try await connection.receive()).frame
        else {
            Issue.record("the stream did not hand the Hello out first")
            return
        }
        #expect(hello.machine.id == vectors.machineID)
        guard case .pong(let pong) = try Hubloo_V1_ServerFrame(serializedBytes: try await connection.receive()).frame
        else {
            Issue.record("the stream did not hand out what followed the Hello")
            return
        }
        #expect(pong.nonce == 7)
        #expect(challenges.received.map(\.count) == [32])
    }

    @Test func dropsTheStreamWhoseHelloDoesNotProveThePinnedKey() async throws {
        let other = P256.Signing.PrivateKey()
        let proofs: [@Sendable (Data) throws -> Data] = [
            { challenge in
                try other.signature(for: RemoteProof.helloMessage(challenge: challenge, machineID: vectors.machineID))
                    .rawRepresentation
            },
            { challenge in
                try serverKey.signature(for: RemoteProof.helloMessage(challenge: challenge, machineID: "mch_another"))
                    .rawRepresentation
            },
            { _ in Data() },
        ]
        for proof in proofs {
            let server = try await streamServer(challenges: Challenges(), proof: proof)
            defer { server.stop() }

            await #expect(throws: RemoteMachineError.serverProofMismatch) {
                try await NetworkStreamTransport.connect(
                    on: server.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
                    keys: .only(person), streamPath: "/v1/stream")
            }
        }
    }

    @Test func dropsTheStreamWhoseHelloCarriesAnotherKey() async throws {
        let other = P256.Signing.PrivateKey()
        var keys = try vectors.server.keys
        keys.signingPublicKey = other.publicKey.derRepresentation
        let server = try await streamServer(challenges: Challenges(), keys: keys) { challenge in
            try other.signature(for: RemoteProof.helloMessage(challenge: challenge, machineID: vectors.machineID))
                .rawRepresentation
        }
        defer { server.stop() }

        await #expect(throws: RemoteMachineError.serverKeyMismatch) {
            try await NetworkStreamTransport.connect(
                on: server.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
                keys: .only(person), streamPath: "/v1/stream")
        }
    }

    @Test func upgradesThePathTheGateGivesAsSigned() async throws {
        let challenges = Challenges()
        let server = try await streamServer(challenges: challenges, target: "/v1/stream?gate=1") { challenge in
            try serverKey.signature(
                for: RemoteProof.helloMessage(challenge: challenge, machineID: vectors.machineID)
            ).rawRepresentation
        }
        defer { server.stop() }

        let connection = try await NetworkStreamTransport.connect(
            on: server.channel(serverKeyID: vectors.server.signingKeyID, gate: QueryGate()),
            machineID: vectors.machineID, keys: .only(person), streamPath: "/v1/stream")
        connection.close()

        #expect(challenges.received.count == 1)
    }

    @Test func aServiceThatNeverSaysHelloTimesOut() async throws {
        let server = try await LocalTLSServer(signingKey: serverKey) { side in
            try await side.acceptUpgrade(try await side.readRequest())
            _ = try? await side.connection.readChunk()
        }
        defer { server.stop() }

        await #expect(throws: TimeoutError.self) {
            try await NetworkStreamTransport.connect(
                on: server.channel(serverKeyID: vectors.server.signingKeyID, timeout: .milliseconds(300)),
                machineID: vectors.machineID, keys: .only(person), streamPath: "/v1/stream")
        }
    }

    @Test func aMachineThatRefusesEveryKeyIsToPairAgain() async throws {
        let refusing = try await LocalTLSServer(signingKey: serverKey) { side in
            _ = try await side.readRequest()
            try await side.respond(status: 401)
        }
        defer { refusing.stop() }
        let failing = try await LocalTLSServer(signingKey: serverKey) { side in
            _ = try await side.readRequest()
            try await side.respond(status: 503)
        }
        defer { failing.stop() }
        let closing = try await LocalTLSServer(
            signingKey: serverKey, acceptsClient: { _ in false },
            handler: { side in
                _ = try await side.readRequest()
                try await side.respond(status: 200)
            })
        defer { closing.stop() }
        let keys = SigningKeys.person(InMemoryUserKey(current: PersonKey.generate(), previous: person))

        for server in [refusing, closing] {
            await #expect(throws: RemoteMachineError.keyRefused) {
                try await NetworkStreamTransport.connect(
                    on: server.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
                    keys: keys, streamPath: "/v1/stream")
            }
        }
        await #expect(throws: WebSocketError.upgradeRefused(status: 503)) {
            try await NetworkStreamTransport.connect(
                on: failing.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
                keys: keys, streamPath: "/v1/stream")
        }
    }

    /// streamServer answers the upgrade of target signed by the person with a Hello carrying keys,
    /// those of the vectors by default, whose proof is proof of its challenge, then a Pong.
    private func streamServer(
        challenges: Challenges, keys: Hubloo_V1_ServerKeys? = nil, target: String = "/v1/stream",
        proof: @escaping @Sendable (Data) throws -> Data
    ) async throws -> LocalTLSServer {
        let vectors = vectors
        let person = person
        let keys = try keys ?? vectors.server.keys
        return try await LocalTLSServer(signingKey: serverKey) { side in
            let request = try await side.readRequest()
            guard request.target == target,
                SignedRequestCheck.keyID(of: request, keys: [person], machineID: vectors.machineID) != nil
            else { return try await side.respond(status: 401) }
            let challenge = try #require(Data(base64URLEncoded: request.headers["hubloo-challenge"] ?? ""))
            challenges.append(challenge)
            try await side.acceptUpgrade(request)
            var hello = Hubloo_V1_ServerFrame()
            hello.hello.machine.id = vectors.machineID
            hello.hello.machine.keys = keys
            hello.hello.serverProof = try proof(challenge)
            try await side.sendFrame(hello.serializedData())
            var pong = Hubloo_V1_ServerFrame()
            pong.pong.nonce = 7
            try await side.sendFrame(pong.serializedData())
            _ = try? await side.connection.readChunk()
        }
    }
}

/// Challenges records the challenges the server received.
private final class Challenges: Sendable {
    private let state = Mutex<[Data]>([])

    var received: [Data] { state.withLock { $0 } }

    func append(_ challenge: Data) { state.withLock { $0.append(challenge) } }
}

/// QueryGate adds a query of its own to the path of each request, as a gate may.
private struct QueryGate: Gate {
    func pass(_ request: HTTPRequest) async throws -> HTTPRequest {
        var request = request
        request.path += "?gate=1"
        return request
    }
}
