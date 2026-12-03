import CryptoKit
import Foundation
import Network
import Security
import SwiftProtobuf
import Synchronization
import Testing

@testable import Kit

/// LocalTLSServer stands in for the network listener of a service in mtls, on a Unix socket of a
/// temporary directory, so that nothing listens on a port: TLS 1.3, a self-signed certificate of its
/// signing key, and a client certificate required, whose key id acceptsClient checks, any by default.
/// Each connection goes to handler.
final class LocalTLSServer: Sendable {
    typealias Handler = @Sendable (ServerSide) async throws -> Void

    let path: String
    private let directory: URL
    private let listener: NWListener

    init(
        signingKey: P256.Signing.PrivateKey, version: tls_protocol_version_t = .TLSv13,
        acceptsClient: @escaping @Sendable (String?) -> Bool = { _ in true }, handler: @escaping Handler
    ) async throws {
        directory = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .appending(path: "kt-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        path = directory.appending(path: "s.sock").path(percentEncoded: false)

        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, version)
        sec_protocol_options_set_max_tls_protocol_version(options, version)
        sec_protocol_options_add_tls_application_protocol(options, "http/1.1")
        let identity = try #require(sec_identity_create(TLSIdentity.make(signingKey, usage: .server)))
        sec_protocol_options_set_local_identity(options, identity)
        sec_protocol_options_set_peer_authentication_required(options, true)
        sec_protocol_options_set_verify_block(
            options,
            { _, trust, complete in
                complete(acceptsClient(RemoteChannel.leafKeyID(of: sec_trust_copy_ref(trust).takeRetainedValue())))
            }, .global())
        let parameters = NWParameters(tls: tls)
        parameters.requiredLocalEndpoint = .unix(path: path)
        listener = try NWListener(using: parameters)

        let ready = OnceContinuation<Void>()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.resume(with: .success(()))
            case .failed(let error): ready.resume(with: .failure(error))
            default: break
            }
        }
        listener.newConnectionHandler = { connection in
            Task {
                let side = ServerSide(connection: connection)
                defer { connection.cancel() }
                do {
                    try await connection.ready()
                    try await handler(side)
                } catch {}
            }
        }
        listener.start(queue: .global())
        try await withCheckedThrowingContinuation { ready.attach($0) }
    }

    /// channel is the channel of the app to the server, pinning serverKeyID.
    func channel(serverKeyID: String, gate: any Gate = OpenGate(), timeout: Duration = .seconds(30)) -> RemoteChannel {
        RemoteChannel(
            endpoint: .unix(path: path), hostHeader: "100.96.140.41:7443", mode: .mtls, serverKeyID: serverKeyID,
            gate: gate, timeout: timeout)
    }

    func stop() {
        listener.cancel()
        try? FileManager.default.removeItem(at: directory)
    }
}

/// ServerSide is a connection of the server, from its side.
struct ServerSide: Sendable {
    /// Request is a request as the server read it.
    struct Request: Sendable {
        let method: String
        let target: String
        let host: String
        /// headers are keyed by their lowercased name.
        let headers: [String: String]
        let body: Data
    }

    let connection: NWConnection

    /// clientKeyID is the key id of the certificate the client presented.
    var clientKeyID: String? {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        else { return nil }
        let leaf = Mutex<SecCertificate?>(nil)
        sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) { certificate in
            leaf.withLock { leaf in
                if leaf == nil { leaf = sec_certificate_copy_ref(certificate).takeRetainedValue() }
            }
        }
        guard let certificate = leaf.withLock({ $0 }), let key = SecCertificateCopyKey(certificate),
            let x963 = SecKeyCopyExternalRepresentation(key, nil) as Data?,
            let publicKey = try? P256.Signing.PublicKey(x963Representation: x963)
        else { return nil }
        return KeyID.of(publicKey)
    }

    /// readRequest reads a request: its head, then as many bytes of body as Content-Length says.
    func readRequest() async throws -> Request {
        var data = Data()
        while data.firstRange(of: Data("\r\n\r\n".utf8)) == nil {
            let (chunk, isComplete) = try await connection.readChunk()
            data.append(chunk)
            if isComplete { break }
        }
        let separator = try #require(data.firstRange(of: Data("\r\n\r\n".utf8)))
        let head = try #require(String(data: data[..<separator.lowerBound], encoding: .utf8))
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        var headers: [String: String] = [:]
        for line in lines {
            let colon = try #require(line.firstIndex(of: ":"))
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(
                in: .whitespaces)
        }
        var body = Data(data[separator.upperBound...])
        let length = headers["content-length"].flatMap(Int.init) ?? 0
        while body.count < length {
            let (chunk, isComplete) = try await connection.readChunk()
            body.append(chunk)
            if isComplete { break }
        }
        return Request(
            method: String(requestLine[0]), target: String(requestLine[1]), host: headers["host"] ?? "",
            headers: headers, body: body)
    }

    /// respond writes an answer and closes the connection.
    func respond(status: Int, body: Data = Data()) async throws {
        let head = "HTTP/1.1 \(status) Status\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        try await connection.write(Data(head.utf8) + body)
    }

    /// respond writes message as the protobuf answer.
    func respond(_ message: some SwiftProtobuf.Message) async throws {
        try await respond(status: 200, body: message.serializedData())
    }

    /// acceptUpgrade answers the upgrade of request to a WebSocket.
    func acceptUpgrade(_ request: Request) async throws {
        let accept = WebSocketCodec.accept(for: try #require(request.headers["sec-websocket-key"]))
        try await connection.write(
            Data(
                ("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    + "Sec-WebSocket-Accept: \(accept)\r\n\r\n").utf8))
    }

    /// sendFrame writes message in one binary frame, unmasked as a server writes it.
    func sendFrame(_ message: Data) async throws {
        var frame = Data([0x82])
        if message.count < 126 {
            frame.append(UInt8(message.count))
        } else {
            frame.append(126)
            frame.append(contentsOf: [UInt8(message.count >> 8), UInt8(message.count & 0xFF)])
        }
        try await connection.write(frame + message)
    }
}

/// SignedRequestCheck verifies a signed request as the service does (docs/remote.md), written apart
/// from RequestSigner so that one does not check the other with its own mistakes.
enum SignedRequestCheck {
    /// keyID returns the key id the request is signed with, nil when its signature does not verify with
    /// the key of that id among keys, or does not cover what the contract says.
    static func keyID(of request: ServerSide.Request, keys: [PersonKey], machineID: String) -> String? {
        guard request.headers["hubloo-machine"] == machineID,
            request.headers["content-digest"]
                == "sha-256=:\(Data(SHA256.hash(data: request.body)).base64EncodedString()):",
            let input = request.headers["signature-input"], input.hasPrefix("hubloo="),
            let signature = request.headers["signature"], signature.hasPrefix("hubloo=:"), signature.hasSuffix(":"),
            let raw = Data(base64Encoded: String(signature.dropFirst(8).dropLast())),
            let keyID = input.firstMatch(of: /;keyid="([^"]+)"/).map({ String($0.1) }),
            input.hasPrefix(#"hubloo=("@method" "@path" "@query" "hubloo-machine" "content-digest");created="#),
            input.hasSuffix(#";alg="ecdsa-p256-sha256""#),
            let key = keys.first(where: { $0.keyID == keyID })
        else { return nil }
        let path = request.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let query = path.count > 1 ? "?" + path[1] : "?"
        let base =
            "\"@method\": \(request.method)\n\"@path\": \(path[0])\n\"@query\": \(query)\n"
            + "\"hubloo-machine\": \(machineID)\n\"content-digest\": \(request.headers["content-digest"] ?? "")\n"
            + "\"@signature-params\": \(input.dropFirst("hubloo=".count))"
        guard let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: raw),
            key.privateKey.publicKey.isValidSignature(parsed, for: Data(base.utf8))
        else { return nil }
        return keyID
    }
}
