import CryptoKit
import Foundation

/// RemoteHeader names the headers of the requests to the network listener of a machine.
enum RemoteHeader {
    /// machine is the identifier of the machine a request is meant for, so that a request signed for
    /// one machine cannot be replayed on another.
    static let machine = "Hubloo-Machine"
    /// challenge carries the random bytes the service signs in the Hello of the stream.
    static let challenge = "Hubloo-Challenge"
    static let contentDigest = "Content-Digest"
    static let signatureInput = "Signature-Input"
    static let signature = "Signature"
}

/// RequestSigner signs the requests to the network listener of a machine with a key of the person: the
/// profile of HTTP message signatures (RFC 9421) of docs/remote.md, labelled hubloo, covering
/// exactly "@method", "@path", "@query", "hubloo-machine" and "content-digest", in that order. It
/// leaves out "@authority", which Cloudflare and other proxies may rewrite.
public struct RequestSigner: Sendable {
    /// label names the signature in Signature-Input and Signature.
    static let label = "hubloo"
    /// algorithm is ECDSA P-256 over SHA-256, the signature r‖s.
    static let algorithm = "ecdsa-p256-sha256"
    static let components = ["@method", "@path", "@query", "hubloo-machine", "content-digest"]

    /// machineID is the machine the requests are meant for.
    public let machineID: String
    /// key is the key that signs.
    public let key: PersonKey
    private let now: @Sendable () -> Date
    private let makeNonce: @Sendable () -> Data

    public init(machineID: String, key: PersonKey) {
        self.init(machineID: machineID, key: key, now: { Date() }, makeNonce: { Self.randomBytes(16) })
    }

    init(
        machineID: String, key: PersonKey, now: @escaping @Sendable () -> Date,
        makeNonce: @escaping @Sendable () -> Data
    ) {
        self.machineID = machineID
        self.key = key
        self.now = now
        self.makeNonce = makeNonce
    }

    /// sign returns request with the headers that sign it, created now with a fresh nonce: any header
    /// of the same name it carried is replaced.
    public func sign(_ request: HTTPRequest) throws -> HTTPRequest {
        let created = Int64(now().timeIntervalSince1970.rounded(.down))
        return try sign(request, created: created, nonce: makeNonce().base64URLEncodedString())
    }

    /// sign returns request signed at created, a Unix time in seconds, with nonce, base64url.
    func sign(_ request: HTTPRequest, created: Int64, nonce: String) throws -> HTTPRequest {
        let digest = Self.contentDigest(of: request.body)
        let parameters = Self.signatureParameters(created: created, nonce: nonce, keyID: key.keyID)
        let base = Self.signatureBase(
            method: request.method, target: request.path, machineID: machineID, contentDigest: digest,
            parameters: parameters)
        let signature = try key.sign(Data(base.utf8))
        var signed = request
        signed.headers = request.headers.filter { name, _ in
            !Self.signedHeaders.contains(name.lowercased())
        }
        signed.headers[RemoteHeader.machine] = machineID
        signed.headers[RemoteHeader.contentDigest] = digest
        signed.headers[RemoteHeader.signatureInput] = "\(Self.label)=\(parameters)"
        signed.headers[RemoteHeader.signature] = "\(Self.label)=:\(signature.base64EncodedString()):"
        return signed
    }

    /// signedHeaders are the lowercased names of the headers sign writes.
    private static let signedHeaders: Set<String> = [
        RemoteHeader.machine, RemoteHeader.contentDigest, RemoteHeader.signatureInput, RemoteHeader.signature,
    ].reduce(into: []) { $0.insert($1.lowercased()) }

    /// contentDigest is the Content-Digest of body (RFC 9530), an empty body included.
    static func contentDigest(of body: Data) -> String {
        "sha-256=:\(Data(SHA256.hash(data: body)).base64EncodedString()):"
    }

    /// signatureParameters is the inner list of the components and its parameters, in the order
    /// created, nonce, keyid, alg: the value of Signature-Input after the label, and of
    /// "@signature-params" in the signature base.
    static func signatureParameters(created: Int64, nonce: String, keyID: String) -> String {
        let list = components.map { "\"\($0)\"" }.joined(separator: " ")
        return "(\(list));created=\(created);nonce=\"\(nonce)\";keyid=\"\(keyID)\";alg=\"\(algorithm)\""
    }

    /// signatureBase is the signature base of RFC 9421 §2.5 of a request to target, its path and query
    /// as sent: a line per component, then "@signature-params", joined by a line feed without a final
    /// one.
    static func signatureBase(
        method: String, target: String, machineID: String, contentDigest: String, parameters: String
    ) -> String {
        let (path, query) = split(target)
        return [
            "\"@method\": \(method)",
            "\"@path\": \(path)",
            "\"@query\": \(query)",
            "\"hubloo-machine\": \(machineID)",
            "\"content-digest\": \(contentDigest)",
            "\"@signature-params\": \(parameters)",
        ].joined(separator: "\n")
    }

    /// split cuts the target of a request into its path and its "@query": "?" followed by the query as
    /// sent, or "?" alone without one.
    static func split(_ target: String) -> (path: String, query: String) {
        guard let mark = target.firstIndex(of: "?") else { return (target, "?") }
        return (String(target[..<mark]), String(target[mark...]))
    }

    /// randomBytes returns count random bytes, from the generator of the system.
    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}
