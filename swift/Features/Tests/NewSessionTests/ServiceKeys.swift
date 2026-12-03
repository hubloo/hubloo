import CryptoKit
import Foundation
import Kit

/// ServiceKeys are the public keys a service gives in Machine.keys, with the sealing key that opens
/// what the app seals for it, as the service does.
struct ServiceKeys {
    let keys: Hubloo_V1_ServerKeys
    /// keyID is the key id of the signing key, which the app pins.
    let keyID: String
    let sealingKey: P256.KeyAgreement.PrivateKey

    /// vectors are the keys of the service of testdata/remote-vectors.json, which the service tests
    /// against as well.
    static func vectors() throws -> ServiceKeys {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../testdata/remote-vectors.json").standardizedFileURL
        let server = try JSONDecoder().decode(VectorFile.self, from: Data(contentsOf: url)).server
        var keys = Hubloo_V1_ServerKeys()
        keys.signingPublicKey = try bytes(server.signingPublicKey)
        keys.sealingPublicKey = try bytes(server.sealingPublicKey)
        keys.sealingKeySignature = try bytes(server.sealingKeySignature)
        return ServiceKeys(
            keys: keys, keyID: server.signingKeyID,
            sealingKey: try P256.KeyAgreement.PrivateKey(derRepresentation: bytes(server.sealingPrivateKeyPKCS8)))
    }

    /// generated are the keys of another service, made for the test.
    static func generated() throws -> ServiceKeys {
        let signing = P256.Signing.PrivateKey()
        let sealing = P256.KeyAgreement.PrivateKey()
        var keys = Hubloo_V1_ServerKeys()
        keys.signingPublicKey = signing.publicKey.derRepresentation
        keys.sealingPublicKey = sealing.publicKey.derRepresentation
        keys.sealingKeySignature = try signing.signature(
            for: Data("hubloo-sealing-key-v1".utf8) + sealing.publicKey.derRepresentation
        ).rawRepresentation
        return ServiceKeys(
            keys: keys, keyID: try KeyID.of(publicKeyDER: signing.publicKey.derRepresentation), sealingKey: sealing)
    }

    /// open opens secrets sealed for the service, as it does.
    func open(_ sealed: Data) throws -> Hubloo_V1_SessionSecrets {
        var recipient = try HPKE.Recipient(
            privateKey: sealingKey, ciphersuite: .P256_SHA256_AES_GCM_256,
            info: Data("hubloo-session-secrets-v1".utf8), encapsulatedKey: sealed.prefix(65))
        return try Hubloo_V1_SessionSecrets(serializedBytes: recipient.open(sealed.dropFirst(65)))
    }

    private static func bytes(_ base64: String) throws -> Data {
        guard let data = Data(base64Encoded: base64) else { throw CocoaError(.coderInvalidValue) }
        return data
    }
}

/// VectorFile is what the tests read of testdata/remote-vectors.json: the keys of the service.
private struct VectorFile: Decodable {
    let server: VectorServer
}

/// VectorServer is the keys of the service in the vectors.
private struct VectorServer: Decodable {
    let sealingKeySignature: String
    let sealingPrivateKeyPKCS8: String
    let sealingPublicKey: String
    let signingKeyID: String
    let signingPublicKey: String

    private enum CodingKeys: String, CodingKey {
        case sealingKeySignature = "sealing_key_signature"
        case sealingPrivateKeyPKCS8 = "sealing_private_key_pkcs8"
        case sealingPublicKey = "sealing_public_key"
        case signingKeyID = "signing_key_id"
        case signingPublicKey = "signing_public_key"
    }
}
