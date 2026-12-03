import CryptoKit
import Foundation
import Synchronization

/// NetworkStreamTransport opens the stream of a machine through its network listener (docs/remote.md):
/// a WebSocket on a connection of its own, through the gate of the machine, its upgrade signed by the
/// key of the person. The upgrade carries a challenge, which the Hello of the service must sign with
/// the key pinned at pairing, in every mode: a stream whose Hello does not is dropped before anything
/// reads it.
public struct NetworkStreamTransport: StreamTransport {
    /// machine is how the machine is reached.
    public let machine: NetworkMachine
    /// machineID is the identifier of the machine, which the upgrade names.
    public let machineID: String
    let keys: SigningKeys
    let gate: any Gate
    let streamPath: String

    /// Creates the stream of machine, named machineID, signing with the key of the person in keys,
    /// through gate, or the gate of the machine when nil. During a change of key, an upgrade the
    /// machine refuses goes again with the previous key.
    public init(machine: NetworkMachine, machineID: String, keys: any UserKey, gate: (any Gate)? = nil) {
        self.init(machine: machine, machineID: machineID, keys: .person(keys), gate: gate ?? machine.gate.gate())
    }

    /// Creates the stream of machine, named machineID, signing with key alone, through gate, or the
    /// gate of the machine when nil.
    public init(machine: NetworkMachine, machineID: String, signingWith key: PersonKey, gate: (any Gate)? = nil) {
        self.init(machine: machine, machineID: machineID, keys: .only(key), gate: gate ?? machine.gate.gate())
    }

    init(
        machine: NetworkMachine, machineID: String, keys: SigningKeys, gate: any Gate, streamPath: String = "/v1/stream"
    ) {
        self.machine = machine
        self.machineID = machineID
        self.keys = keys
        self.gate = gate
        self.streamPath = streamPath
    }

    public func connect() async throws -> any StreamConnection {
        let channel = try RemoteChannel(machine: machine, gate: gate, timeout: .seconds(30))
        return try await Self.connect(on: channel, machineID: machineID, keys: keys, streamPath: streamPath)
    }

    /// connect opens the stream on channel for machineID with the first of keys the machine takes, and
    /// checks the proof of its Hello against the key pinned for the channel. Each attempt, from
    /// connecting to the Hello, is bounded by the timeout of the channel. A machine that refuses every
    /// key throws RemoteMachineError.keyRefused.
    static func connect(
        on channel: RemoteChannel, machineID: String, keys: SigningKeys, streamPath: String,
        challenge: Data = RequestSigner.randomBytes(32)
    ) async throws -> any StreamConnection {
        do {
            return try await attempt(
                on: channel, machineID: machineID, keys: keys, streamPath: streamPath, challenge: challenge)
        } catch  where isKeyRefusal(error, mode: channel.mode) {
            throw RemoteMachineError.keyRefused
        }
    }

    /// isKeyRefusal tells whether error, the last attempt of a stream, says the machine refused its
    /// key: a 401 to the upgrade in every mode, and in mtls a handshake broken off, which TLS 1.3 shows
    /// once the client took it for done.
    static func isKeyRefusal(_ error: any Error, mode: NetworkMode) -> Bool {
        if let error = error as? WebSocketError, error == .upgradeRefused(status: 401) { return true }
        return mode == .mtls && SigningKeys.isRefusal(error)
    }

    private static func attempt(
        on channel: RemoteChannel, machineID: String, keys: SigningKeys, streamPath: String, challenge: Data
    ) async throws -> any StreamConnection {
        try await keys.first(
            { key in
                try await withTimeout(channel.timeout) {
                    let socket = try await upgrade(
                        on: channel, machineID: machineID, key: key, streamPath: streamPath, challenge: challenge)
                    do {
                        let hello = try await socket.receive()
                        try checkHello(
                            hello, challenge: challenge, machineID: machineID, pinnedKeyID: channel.serverKeyID)
                        return HelloFirstConnection(hello: hello, connection: socket) as any StreamConnection
                    } catch {
                        socket.close()
                        throw error
                    }
                }
            }, refused: { _ in false })
    }

    /// upgrade connects presenting key and upgrades the connection to the stream, the upgrade passed
    /// through the gate and signed for machineID.
    private static func upgrade(
        on channel: RemoteChannel, machineID: String, key: PersonKey, streamPath: String, challenge: Data
    ) async throws -> WebSocketConnection {
        let request = try RequestSigner(machineID: machineID, key: key).sign(
            try await channel.gate.pass(
                HTTPRequest(
                    method: "GET", path: streamPath,
                    headers: [RemoteHeader.challenge: challenge.base64URLEncodedString()])))
        let connection = try await channel.open(presenting: key)
        do {
            let proof = WebSocketCodec.makeKey()
            try await connection.writeRequest(
                WebSocketCodec.upgradeRequest(
                    path: request.path, key: proof, host: channel.hostHeader, headers: request.headers))
            let socket = WebSocketConnection(bytes: NWByteStream(connection: connection))
            try await socket.readUpgrade(key: proof)
            return socket
        } catch {
            connection.cancel()
            throw error
        }
    }

    /// checkHello throws unless message is a Hello whose machine carries the signing key of the key id
    /// pinnedKeyID (RemoteMachineError.serverKeyMismatch otherwise), and whose proof is the signature
    /// by that key of challenge for machineID (RemoteMachineError.serverProofMismatch otherwise).
    static func checkHello(_ message: Data, challenge: Data, machineID: String, pinnedKeyID: String) throws {
        guard case .hello(let hello) = try Hubloo_V1_ServerFrame(serializedBytes: message).frame else {
            throw WebSocketError.protocolViolation
        }
        let der = hello.machine.keys.signingPublicKey
        guard (try? KeyID.of(publicKeyDER: der)) == pinnedKeyID,
            let serverKey = try? P256.Signing.PublicKey(derRepresentation: der)
        else { throw RemoteMachineError.serverKeyMismatch }
        guard
            RemoteProof.isValidHello(
                proof: hello.serverProof, challenge: challenge, machineID: machineID, serverKey: serverKey)
        else { throw RemoteMachineError.serverProofMismatch }
    }
}

/// HelloFirstConnection is a stream whose Hello was read to check its proof: it hands the Hello out
/// first, then what the stream carries.
final class HelloFirstConnection: StreamConnection {
    private let hello: Mutex<Data?>
    private let connection: any StreamConnection

    init(hello: Data, connection: any StreamConnection) {
        self.hello = Mutex(hello)
        self.connection = connection
    }

    func send(_ message: Data) async throws {
        try await connection.send(message)
    }

    func receive() async throws -> Data {
        if let hello = hello.withLock({ hello in hello.take() }) { return hello }
        return try await connection.receive()
    }

    func close() {
        connection.close()
    }
}
