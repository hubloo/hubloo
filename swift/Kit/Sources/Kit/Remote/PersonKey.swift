import CryptoKit
import Foundation

/// KeyID names the P-256 keys of the remote machines: the SHA-256 of the DER of their
/// SubjectPublicKeyInfo, base64url without padding (docs/remote.md).
public enum KeyID {
    /// of returns the key id of der, the DER of the SubjectPublicKeyInfo of a P-256 key, hashed as
    /// given; it throws RemoteMachineError.invalidKey for anything else.
    public static func of(publicKeyDER der: Data) throws(RemoteMachineError) -> String {
        guard (try? P256.Signing.PublicKey(derRepresentation: der)) != nil else { throw .invalidKey }
        return Data(SHA256.hash(data: der)).base64URLEncodedString()
    }

    /// of returns the key id of key, from the DER CryptoKit writes, as Go writes it.
    static func of(_ key: P256.Signing.PublicKey) -> String {
        Data(SHA256.hash(data: key.derRepresentation)).base64URLEncodedString()
    }
}

/// PersonKey is a key a person signs with: an ECDSA P-256 key, the curve the TLS stack of Apple takes
/// for a client identity. Its description, debug description and mirror show its key id alone.
public struct PersonKey: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    let privateKey: P256.Signing.PrivateKey
    /// keyID is the identifier of the key.
    public let keyID: String
    /// publicKeyDER is the DER of the SubjectPublicKeyInfo of the key, as it travels.
    public let publicKeyDER: Data

    init(privateKey: P256.Signing.PrivateKey) {
        self.privateKey = privateKey
        publicKeyDER = privateKey.publicKey.derRepresentation
        keyID = KeyID.of(privateKey.publicKey)
    }

    /// generate makes a new key.
    public static func generate() -> PersonKey {
        PersonKey(privateKey: P256.Signing.PrivateKey())
    }

    /// init(rawRepresentation:) reads a key kept by rawRepresentation.
    init(rawRepresentation: Data) throws(RemoteMachineError) {
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: rawRepresentation) else { throw .invalidKey }
        self.init(privateKey: key)
    }

    /// rawRepresentation is the private scalar of the key, as a store keeps it.
    var rawRepresentation: Data { privateKey.rawRepresentation }

    /// sign returns the signature r‖s of 64 bytes by the key over the SHA-256 of message.
    func sign(_ message: Data) throws -> Data {
        try privateKey.signature(for: message).rawRepresentation
    }

    public static func == (lhs: PersonKey, rhs: PersonKey) -> Bool { lhs.keyID == rhs.keyID }

    public var description: String { "PersonKey(\(keyID))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["keyID": keyID], displayStyle: .struct) }
}

extension P256.Signing.PublicKey {
    /// isValidSignature tells whether signature, r‖s, is a signature by the key over the SHA-256 of
    /// message.
    func isValidSignature(_ signature: Data, of message: Data) -> Bool {
        guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return isValidSignature(signature, for: message)
    }
}

extension Data {
    /// base64URLEncodedString is the base64url of the bytes, without padding (RFC 4648 §5).
    func base64URLEncodedString() -> String {
        base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    /// init(base64URLEncoded:) reads base64url, with or without its padding; nil for anything else,
    /// the plain base64 alphabet included.
    init?(base64URLEncoded text: String) {
        guard !text.contains(where: { $0 == "+" || $0 == "/" }) else { return nil }
        var base64 = text.replacing("-", with: "+").replacing("_", with: "/")
        switch base64.count % 4 {
        case 1: return nil
        case 2: base64 += "=="
        case 3: base64 += "="
        default: break
        }
        self.init(base64Encoded: base64)
    }
}
