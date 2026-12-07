import CryptoKit
import Foundation
import Network
import Security
import Synchronization

/// NetworkAddress is where the network listener of a machine is reached: an https URL of a host, with
/// its port when it is not 443, and no path. Plain HTTP never leaves the app.
struct NetworkAddress: Sendable, Equatable {
    let host: String
    let port: UInt16
    /// hostHeader is the Host of the requests, as the URL wrote it.
    let hostHeader: String

    init(_ address: String) throws(RemoteMachineError) {
        guard let components = URLComponents(string: address), components.scheme?.lowercased() == "https",
            let host = components.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty,
            components.user == nil, components.password == nil, components.query == nil,
            components.fragment == nil, components.path.isEmpty || components.path == "/"
        else { throw .invalidAddress }
        let port = components.port ?? 443
        guard let port = UInt16(exactly: port), port > 0 else { throw .invalidAddress }
        self.host = host
        self.port = port
        let shown = host.contains(":") ? "[\(host)]" : host
        hostHeader = port == 443 ? shown : "\(shown):\(port)"
    }

    var endpoint: NWEndpoint {
        .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .https)
    }
}

/// RemoteChannel opens the connections to the network listener of one machine. In mtls, TLS 1.3 only:
/// the service proves the key pinned at pairing, whatever its certificate says otherwise, and the app
/// presents a certificate of the key of the person. Behind Cloudflare, the TLS of the system. ALPN
/// asks for HTTP/1.1, which the app speaks.
struct RemoteChannel: Sendable {
    let endpoint: NWEndpoint
    let hostHeader: String
    let mode: NetworkMode
    let serverKeyID: String
    let gate: any Gate
    /// timeout bounds a request, from connecting to the end of the answer.
    let timeout: Duration

    init(machine: NetworkMachine, gate: any Gate, timeout: Duration) throws(RemoteMachineError) {
        let address = try NetworkAddress(machine.address)
        self.init(
            endpoint: address.endpoint, hostHeader: address.hostHeader, mode: machine.mode,
            serverKeyID: machine.serverKeyID, gate: gate, timeout: timeout)
    }

    init(
        endpoint: NWEndpoint, hostHeader: String, mode: NetworkMode, serverKeyID: String, gate: any Gate,
        timeout: Duration
    ) {
        self.endpoint = endpoint
        self.hostHeader = hostHeader
        self.mode = mode
        self.serverKeyID = serverKeyID
        self.gate = gate
        self.timeout = timeout
    }

    /// open connects presenting key and returns once TLS is up. A service that does not prove the
    /// pinned key throws RemoteMachineError.serverKeyMismatch.
    func open(presenting key: PersonKey) async throws -> NWConnection {
        let pin = PinCheck()
        let connection = NWConnection(to: endpoint, using: try parameters(presenting: key, pin: pin))
        do {
            try await connection.ready()
            return connection
        } catch {
            connection.cancel()
            if pin.failed { throw RemoteMachineError.serverKeyMismatch }
            throw error
        }
    }

    /// exchange passes request through the gate, then sign, and sends it on a connection of its own
    /// presenting key; it returns the answer, and sets written once the request starts to leave.
    /// Cancelling the task cancels the request, and a request past its timeout, or the timeout of the
    /// channel when it has none, throws TimeoutError.
    func exchange(
        _ request: HTTPRequest, presenting key: PersonKey,
        sign: @escaping @Sendable (HTTPRequest) throws -> HTTPRequest = { $0 }, written: WriteMark? = nil
    ) async throws -> HTTPResponse {
        let timeout = request.timeout(or: self.timeout)
        let request = try sign(try await gate.pass(request))
        let bytes = HTTPCodec.encode(request, host: hostHeader)
        return try await withTimeout(timeout) {
            let connection = try await open(presenting: key)
            defer { connection.cancel() }
            written?.set()
            try await connection.writeRequest(bytes)
            return try HTTPCodec.decode(await connection.readToEnd())
        }
    }

    /// parameters are those of a connection presenting key, whose check of the key of the service
    /// tells pin when it fails.
    func parameters(presenting key: PersonKey, pin: PinCheck) throws -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_add_tls_application_protocol(options, "http/1.1")
        if mode == .mtls {
            sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
            sec_protocol_options_set_max_tls_protocol_version(options, .TLSv13)
            guard let identity = sec_identity_create(try TLSIdentity.make(key.privateKey)) else {
                throw RemoteMachineError.invalidKey
            }
            sec_protocol_options_set_local_identity(options, identity)
            let pinned = serverKeyID
            sec_protocol_options_set_verify_block(
                options,
                { _, trust, complete in
                    let proven = Self.leafKeyID(of: sec_trust_copy_ref(trust).takeRetainedValue()) == pinned
                    if !proven { pin.fail() }
                    complete(proven)
                }, Self.verifyQueue)
        }
        return NWParameters(tls: tls)
    }

    /// leafKeyID is the key id of the public key of the certificate trust evaluates, nil when it is
    /// not a P-256 key.
    static func leafKeyID(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
            let key = SecCertificateCopyKey(leaf),
            let x963 = SecKeyCopyExternalRepresentation(key, nil) as Data?,
            let publicKey = try? P256.Signing.PublicKey(x963Representation: x963)
        else { return nil }
        return KeyID.of(publicKey)
    }

    private static let verifyQueue = DispatchQueue(label: "com.hubloo.kit.pin")
}

/// PinCheck tells whether the key of the service failed the pin, which Network.framework reports as
/// any failure of the handshake.
final class PinCheck: Sendable {
    private let state = Mutex(false)

    func fail() { state.withLock { $0 = true } }

    var failed: Bool { state.withLock { $0 } }
}

/// WriteMark tells whether a request started to leave, after which the machine may have served it.
final class WriteMark: Sendable {
    private let state = Mutex(false)

    func set() { state.withLock { $0 = true } }

    var isSet: Bool { state.withLock { $0 } }
}

/// Unretryable carries the failure of an attempt that no other key may make again, as a request that
/// failed once written, which the machine may have served: it ends the attempts with the failure it
/// carries.
struct Unretryable: Error {
    let error: any Error
}

/// SigningKeys are the keys a transport presents and signs with, in the order it tries them: the key
/// the machine took last, if it is still held, first. The copies of a transport share it.
final class SigningKeys: Sendable {
    private enum Source {
        case person(any UserKey)
        case only(PersonKey)
    }

    private let source: Source
    /// taken is the key id of the key the machine took last.
    private let taken = Mutex<String?>(nil)

    private init(_ source: Source) {
        self.source = source
    }

    /// person is every key the person holds, theirs first: during a change of key, the previous one
    /// serves a machine the change has not reached yet, and a key another device made before the
    /// keychain synced serves the machines paired with it.
    static func person(_ store: any UserKey) -> SigningKeys { SigningKeys(.person(store)) }

    /// only is one key, as a change of key uses each.
    static func only(_ key: PersonKey) -> SigningKeys { SigningKeys(.only(key)) }

    /// keys returns the keys to try; RemoteMachineError.noPersonKey when the person has none.
    func keys() async throws -> [PersonKey] {
        switch source {
        case .only(let key):
            return [key]
        case .person(let store):
            var keys = try await store.heldKeys()
            guard !keys.isEmpty else { throw RemoteMachineError.noPersonKey }
            if let taken = taken.withLock({ $0 }), let index = keys.firstIndex(where: { $0.keyID == taken }) {
                keys.insert(keys.remove(at: index), at: 0)
            }
            return keys
        }
    }

    /// first runs attempt with each key in turn, until a machine does not refuse it: refused tells a
    /// refusal from what attempt returns, isRefusal from what it throws. A refusal is a request the
    /// machine did not serve, so it may go again with another key; an Unretryable failure ends the
    /// attempts. The last key's outcome is returned as it is.
    func first<Value: Sendable>(
        _ attempt: (PersonKey) async throws -> Value, refused: (Value) -> Bool
    ) async throws -> Value {
        let keys = try await keys()
        for (index, key) in keys.enumerated() {
            let isLast = index == keys.count - 1
            do {
                let value = try await attempt(key)
                if refused(value) && !isLast { continue }
                if !refused(value) { taken.withLock { $0 = key.keyID } }
                return value
            } catch let failure as Unretryable {
                // The key the machine took last may be the one it refuses now: start again from the
                // current key.
                if Self.isRefusal(failure.error) { taken.withLock { $0 = nil } }
                throw failure.error
            } catch {
                guard !isLast, Self.isRefusal(error) else { throw error }
            }
        }
        throw RemoteMachineError.noPersonKey
    }

    /// isRefusal tells whether error may come from a machine refusing a key: an answer 401 to the
    /// upgrade of the stream, or, in mtls, a handshake the service broke off. TLS 1.3 lets the client
    /// take the handshake for done before the service checks its certificate, so the refusal shows as
    /// a connection broken or closed without an answer.
    static func isRefusal(_ error: any Error) -> Bool {
        if let error = error as? NWError {
            switch error {
            case .tls: return true
            case .posix(let code): return [.EPIPE, .ECONNRESET, .ENOTCONN, .ECONNABORTED, .ECANCELED].contains(code)
            default: return false
            }
        }
        if let error = error as? HTTPError { return error == .malformedResponse }
        if let error = error as? WebSocketError {
            return error == .upgradeRefused(status: 401) || error == .closed(code: nil) || error == .malformedUpgrade
        }
        return false
    }
}
