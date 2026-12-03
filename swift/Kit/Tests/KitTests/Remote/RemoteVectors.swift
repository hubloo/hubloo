import CryptoKit
import Foundation
import Testing

@testable import Kit

/// RemoteVectors are the test vectors of docs/remote.md, testdata/remote-vectors.json, which the
/// service tests against as well: both sides agree byte for byte. Binary values are standard base64.
struct RemoteVectors: Decodable {
    let machineID: String
    let person: VectorKey
    let newPersonKey: VectorKey
    let server: VectorServer
    let signedRequests: [VectorSignedRequest]
    let pairing: VectorPairing
    let hello: VectorHello
    let addKey: VectorAddKey
    let sealedSecrets: VectorSealedSecrets

    private enum CodingKeys: String, CodingKey {
        case person, server, pairing, hello
        case machineID = "machine_id", newPersonKey = "new_person_key", signedRequests = "signed_requests"
        case addKey = "add_key", sealedSecrets = "sealed_secrets"
    }

    /// load reads the vectors from the repository, beside this package.
    static func load() throws -> RemoteVectors {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../../testdata/remote-vectors.json").standardizedFileURL
        return try JSONDecoder().decode(RemoteVectors.self, from: Data(contentsOf: url))
    }
}

/// bytes decodes standard base64, failing the test otherwise.
func bytes(_ base64: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> Data {
    try #require(Data(base64Encoded: base64), sourceLocation: sourceLocation)
}

/// VectorKey is a key of a person in the vectors.
struct VectorKey: Decodable {
    let keyID: String
    let privateKeyPKCS8: String
    let publicKey: String

    private enum CodingKeys: String, CodingKey {
        case keyID = "key_id", privateKeyPKCS8 = "private_key_pkcs8", publicKey = "public_key"
    }

    var personKey: PersonKey {
        get throws { PersonKey(privateKey: try P256.Signing.PrivateKey(derRepresentation: bytes(privateKeyPKCS8))) }
    }
}

/// VectorServer is the keys of the service in the vectors.
struct VectorServer: Decodable {
    let sealingKeySignature: String
    let sealingPrivateKeyPKCS8: String
    let sealingPublicKey: String
    let signingKeyID: String
    let signingPrivateKeyPKCS8: String
    let signingPublicKey: String

    private enum CodingKeys: String, CodingKey {
        case sealingKeySignature = "sealing_key_signature"
        case sealingPrivateKeyPKCS8 = "sealing_private_key_pkcs8"
        case sealingPublicKey = "sealing_public_key"
        case signingKeyID = "signing_key_id"
        case signingPrivateKeyPKCS8 = "signing_private_key_pkcs8"
        case signingPublicKey = "signing_public_key"
    }

    var signingKey: P256.Signing.PrivateKey {
        get throws { try P256.Signing.PrivateKey(derRepresentation: bytes(signingPrivateKeyPKCS8)) }
    }

    var keys: Hubloo_V1_ServerKeys {
        get throws {
            var keys = Hubloo_V1_ServerKeys()
            keys.signingPublicKey = try bytes(signingPublicKey)
            keys.sealingPublicKey = try bytes(sealingPublicKey)
            keys.sealingKeySignature = try bytes(sealingKeySignature)
            return keys
        }
    }
}

/// VectorSignedRequest is a signed request of the vectors and its signature base.
struct VectorSignedRequest: Decodable {
    let body: String
    let contentDigest: String
    let created: Int64
    let method: String
    let nonce: String
    let path: String
    let query: String
    let signature: String
    let signatureBase: String
    let signatureInput: String

    private enum CodingKeys: String, CodingKey {
        case body, created, method, nonce, path, query, signature
        case contentDigest = "content_digest", signatureBase = "signature_base"
        case signatureInput = "signature_input"
    }
}

/// VectorPairing is the pairing code of the vectors and its proof.
struct VectorPairing: Decodable {
    let address: String
    let code: String
    let codeID: String
    let mode: String
    let personKeyID: String
    let proof: String
    let secret: String
    let serverKeyID: String

    private enum CodingKeys: String, CodingKey {
        case address, code, mode, proof, secret
        case codeID = "code_id", personKeyID = "person_key_id", serverKeyID = "server_key_id"
    }
}

/// VectorHello is the challenge of a stream and the proof of its Hello.
struct VectorHello: Decodable {
    let challenge: String
    let digest: String
    let serverProof: String

    private enum CodingKeys: String, CodingKey {
        case challenge, digest
        case serverProof = "server_proof"
    }
}

/// VectorAddKey is the proof of a new key of the person.
struct VectorAddKey: Decodable {
    let digest: String
    let keyID: String
    let proof: String
    let userID: String

    private enum CodingKeys: String, CodingKey {
        case digest, proof
        case keyID = "key_id", userID = "user_id"
    }
}

/// VectorSealedSecrets is secrets sealed for the sealing key of the vectors.
struct VectorSealedSecrets: Decodable {
    let claudeSettingsJSON: String
    let credentials: [String: String]
    let env: [String: String]
    let info: String
    let plaintext: String
    let sealed: String

    private enum CodingKeys: String, CodingKey {
        case credentials, env, info, plaintext, sealed
        case claudeSettingsJSON = "claude_settings_json"
    }
}
