import CryptoKit
import Foundation
import Network
import Synchronization
import Testing

@testable import Kit

/// The network transport against a TLS server of the test that stands in for a service in mtls, its
/// certificate made from the signing key of the vectors: the pin, the client identity, the signature
/// of each request, the gate and the change of key, as Network.framework runs them.
@Suite(.timeLimit(.minutes(1))) struct NetworkTransportTests {
    let vectors: RemoteVectors
    let serverKey: P256.Signing.PrivateKey
    let person: PersonKey

    init() throws {
        vectors = try RemoteVectors.load()
        serverKey = try vectors.server.signingKey
        person = try vectors.person.personKey
    }

    @Test func sendsARequestSignedByTheKeyItPresents() async throws {
        let seen = Mutex<(request: ServerSide.Request, clientKeyID: String?)?>(nil)
        let server = try await LocalTLSServer(signingKey: serverKey) { side in
            let request = try await side.readRequest()
            seen.withLock { $0 = (request, side.clientKeyID) }
            try await side.respond(status: 200, body: Data("pong".utf8))
        }
        defer { server.stop() }

        let response = try await NetworkTransport.send(
            HTTPRequest(method: "POST", path: "/v1/sessions?archived=true", body: Data(#"{"title":"hello"}"#.utf8)),
            on: server.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
            keys: .person(InMemoryUserKey(current: person)))

        #expect(response.status == 200)
        #expect(response.body == Data("pong".utf8))
        let (request, clientKeyID) = try #require(seen.withLock { $0 })
        #expect(clientKeyID == person.keyID)
        #expect(request.host == "100.96.140.41:7443")
        #expect(request.target == "/v1/sessions?archived=true")
        #expect(SignedRequestCheck.keyID(of: request, keys: [person], machineID: vectors.machineID) == person.keyID)
        #expect(SignedRequestCheck.keyID(of: request, keys: [person], machineID: "mch_another") == nil)
    }

    @Test func waitsForARequestAsLongAsItsOwnTimeoutSays() async throws {
        let server = try await LocalTLSServer(signingKey: serverKey) { side in
            _ = try await side.readRequest()
            try await Task.sleep(for: .milliseconds(600))
            try await side.respond(status: 200)
        }
        defer { server.stop() }

        let response = try await NetworkTransport.send(
            HTTPRequest(method: "POST", path: "/v1/machine/tools/remember/join", timeout: .seconds(30)),
            on: server.channel(serverKeyID: vectors.server.signingKeyID, timeout: .milliseconds(300)),
            machineID: vectors.machineID, keys: .only(person))

        #expect(response.status == 200, "the request outlives the timeout of the channel")
    }

    @Test func givesUpARequestPastItsOwnTimeout() async throws {
        let server = try await LocalTLSServer(signingKey: serverKey) { side in
            _ = try await side.readRequest()
            _ = try? await side.connection.readChunk()
        }
        defer { server.stop() }

        await #expect(throws: TimeoutError.self) {
            try await NetworkTransport.send(
                HTTPRequest(method: "GET", path: "/v1/machine", timeout: .milliseconds(300)),
                on: server.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
                keys: .only(person))
        }
    }

    @Test func refusesAServiceThatDoesNotProveThePinnedKey() async throws {
        let server = try await LocalTLSServer(signingKey: P256.Signing.PrivateKey()) { side in
            _ = try await side.readRequest()
            try await side.respond(status: 200)
        }
        defer { server.stop() }

        await #expect(throws: RemoteMachineError.serverKeyMismatch) {
            try await NetworkTransport.send(
                HTTPRequest(method: "GET", path: "/v1/machine"),
                on: server.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
                keys: .only(person))
        }
    }

    @Test func refusesAServiceThatSpeaksAnOlderTLS() async throws {
        let server = try await LocalTLSServer(signingKey: serverKey, version: .TLSv12) { side in
            _ = try await side.readRequest()
            try await side.respond(status: 200)
        }
        defer { server.stop() }

        await #expect(throws: (any Error).self) {
            try await NetworkTransport.send(
                HTTPRequest(method: "GET", path: "/v1/machine"),
                on: server.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
                keys: .only(person))
        }
    }

    @Test func passesEachRequestThroughTheGateBeforeSigningIt() async throws {
        let seen = Mutex<ServerSide.Request?>(nil)
        let server = try await LocalTLSServer(signingKey: serverKey) { side in
            let request = try await side.readRequest()
            seen.withLock { $0 = request }
            try await side.respond(status: 204)
        }
        defer { server.stop() }

        _ = try await NetworkTransport.send(
            HTTPRequest(method: "GET", path: "/v1/health"),
            on: server.channel(serverKeyID: vectors.server.signingKeyID, gate: HeaderGate()),
            machineID: vectors.machineID, keys: .only(person))

        let request = try #require(seen.withLock { $0 })
        #expect(request.headers["cf-access-client-id"] == "gate")
        #expect(SignedRequestCheck.keyID(of: request, keys: [person], machineID: vectors.machineID) == person.keyID)
    }

    @Test func signsAgainWithThePreviousKeyForAMachineAChangeOfKeyHasNotReached() async throws {
        let new = PersonKey.generate()
        let signers = Mutex<[String?]>([])
        let server = try await LocalTLSServer(signingKey: serverKey) { side in
            let request = try await side.readRequest()
            let keyID = SignedRequestCheck.keyID(of: request, keys: [person, new], machineID: vectors.machineID)
            signers.withLock { $0.append(keyID) }
            try await side.respond(status: keyID == person.keyID ? 200 : 401)
        }
        defer { server.stop() }
        let keys = SigningKeys.person(InMemoryUserKey(current: new, previous: person))
        let channel = server.channel(serverKeyID: vectors.server.signingKeyID)

        let response = try await NetworkTransport.send(
            HTTPRequest(method: "POST", path: "/v1/sessions", body: Data("{}".utf8)), on: channel,
            machineID: vectors.machineID, keys: keys)
        let next = try await NetworkTransport.send(
            HTTPRequest(method: "GET", path: "/v1/machine"), on: channel, machineID: vectors.machineID, keys: keys)

        #expect(response.status == 200)
        #expect(next.status == 200)
        #expect(signers.withLock { $0 } == [new.keyID, person.keyID, person.keyID])
    }

    @Test func neverSendsAgainARequestThatMayHaveBeenServed() async throws {
        let new = PersonKey.generate()
        let received = Mutex<[String]>([])
        let server = try await LocalTLSServer(signingKey: serverKey) { side in
            let request = try await side.readRequest()
            received.withLock { $0.append(request.method) }
            side.connection.cancel()
        }
        defer { server.stop() }
        let keys = SigningKeys.person(InMemoryUserKey(current: new, previous: person))
        let channel = server.channel(serverKeyID: vectors.server.signingKeyID)

        await #expect(throws: (any Error).self) {
            try await NetworkTransport.send(
                HTTPRequest(method: "POST", path: "/v1/sessions/ses_1/messages", body: Data("hi".utf8)), on: channel,
                machineID: vectors.machineID, keys: keys)
        }
        #expect(received.withLock { $0 } == ["POST"])

        await #expect(throws: (any Error).self) {
            try await NetworkTransport.send(
                HTTPRequest(method: "GET", path: "/v1/machine"), on: channel, machineID: vectors.machineID, keys: keys)
        }
        #expect(received.withLock { $0 } == ["POST", "GET", "GET"])
    }

    @Test func aKeyRefusedAtTheHandshakeIsARefusal() async throws {
        let server = try await LocalTLSServer(
            signingKey: serverKey, acceptsClient: { _ in false },
            handler: { side in
                _ = try await side.readRequest()
                try await side.respond(status: 200)
            })
        defer { server.stop() }

        do {
            _ = try await NetworkTransport.send(
                HTTPRequest(method: "GET", path: "/v1/machine"),
                on: server.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
                keys: .only(person))
            Issue.record("the machine took a key it refuses")
        } catch {
            #expect(!(error is TimeoutError))
            #expect(SigningKeys.isRefusal(error), "\(error)")
        }
    }

    @Test func presentsThePreviousKeyToAMachineThatRefusesTheNewOneAtTheHandshake() async throws {
        let new = PersonKey.generate()
        let presented = Mutex<[String?]>([])
        let server = try await LocalTLSServer(
            signingKey: serverKey,
            acceptsClient: { keyID in
                presented.withLock { $0.append(keyID) }
                return keyID == person.keyID
            },
            handler: { side in
                let request = try await side.readRequest()
                let signed = SignedRequestCheck.keyID(of: request, keys: [person], machineID: vectors.machineID)
                try await side.respond(status: signed == side.clientKeyID ? 200 : 401)
            })
        defer { server.stop() }

        let response = try await NetworkTransport.send(
            HTTPRequest(method: "GET", path: "/v1/machine"),
            on: server.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
            keys: .person(InMemoryUserKey(current: new, previous: person)))

        #expect(response.status == 200)
        #expect(presented.withLock { $0 } == [new.keyID, person.keyID])
    }

    @Test func reachesAMachinePairedWithTheKeyAnotherDeviceMade() async throws {
        let mine = PersonKey.generate()
        let items = MemoryKeyItems()
        for key in [person, mine] {
            items.setValue(key.rawRepresentation.base64EncodedString(), account: "person-key.\(key.keyID)")
        }
        items.setValue(mine.keyID, account: "current-person-key")
        let presented = Mutex<[String?]>([])
        let server = try await LocalTLSServer(
            signingKey: serverKey,
            acceptsClient: { keyID in
                presented.withLock { $0.append(keyID) }
                return keyID == person.keyID
            },
            handler: { side in
                _ = try await side.readRequest()
                try await side.respond(status: 200)
            })
        defer { server.stop() }

        let response = try await NetworkTransport.send(
            HTTPRequest(method: "GET", path: "/v1/sessions"),
            on: server.channel(serverKeyID: vectors.server.signingKeyID), machineID: vectors.machineID,
            keys: .person(KeychainUserKey(items: items, place: .iCloud)))

        #expect(response.status == 200)
        #expect(presented.withLock { $0 } == [mine.keyID, person.keyID])
    }

    @Test func withoutAKeyThePersonIsNotPaired() async throws {
        let channel = RemoteChannel(
            endpoint: .unix(path: "/nonexistent/s.sock"), hostHeader: "h", mode: .mtls, serverKeyID: "k",
            gate: OpenGate(), timeout: .seconds(5))

        await #expect(throws: RemoteMachineError.noPersonKey) {
            try await NetworkTransport.send(
                HTTPRequest(method: "GET", path: "/v1/machine"), on: channel, machineID: "mch_01",
                keys: .person(InMemoryUserKey()))
        }
    }

    @Test func aMachineWithAnInvalidAddressIsNotReached() async throws {
        let machine = NetworkMachine(
            address: "http://hubloo.example.com", mode: .cloudflare, serverKeyID: "k", userID: "usr_01")

        await #expect(throws: RemoteMachineError.invalidAddress) {
            try await NetworkTransport(machine: machine, machineID: "mch_01", signingWith: person).send(
                HTTPRequest(method: "GET", path: "/v1/machine"))
        }
        await #expect(throws: RemoteMachineError.invalidAddress) {
            try await NetworkStreamTransport(machine: machine, machineID: "mch_01", keys: InMemoryUserKey()).connect()
        }
    }
}

/// HeaderGate adds a header of its own to each request, as Cloudflare Access would.
private struct HeaderGate: Gate {
    func pass(_ request: HTTPRequest) async throws -> HTTPRequest {
        var request = request
        request.headers["CF-Access-Client-Id"] = "gate"
        return request
    }
}
