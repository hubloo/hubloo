import CryptoKit
import Foundation
import Testing

@testable import Kit

/// The vectors of docs/remote.md, which the service checks too: the app computes the same bytes.
@Suite struct RemoteVectorTests {
    let vectors: RemoteVectors

    init() throws {
        vectors = try RemoteVectors.load()
    }

    @Test func computesTheKeyIDsOfTheVectors() throws {
        for (publicKey, keyID) in [
            (vectors.person.publicKey, vectors.person.keyID),
            (vectors.newPersonKey.publicKey, vectors.newPersonKey.keyID),
            (vectors.server.signingPublicKey, vectors.server.signingKeyID),
        ] {
            #expect(try KeyID.of(publicKeyDER: bytes(publicKey)) == keyID)
        }
        let person = try vectors.person.personKey
        #expect(person.keyID == vectors.person.keyID)
        #expect(person.publicKeyDER == (try bytes(vectors.person.publicKey)))
    }

    @Test func refusesAKeyIDOfAnythingButAP256Key() {
        #expect(throws: RemoteMachineError.invalidKey) { try KeyID.of(publicKeyDER: Data("not a key".utf8)) }
        let x25519 = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        #expect(throws: RemoteMachineError.invalidKey) { try KeyID.of(publicKeyDER: x25519) }
    }

    @Test func writesTheSignatureBasesAndHeadersOfTheVectors() throws {
        let key = try vectors.person.personKey
        for request in vectors.signedRequests {
            let target = request.query.isEmpty ? request.path : request.path + "?" + request.query
            let signer = RequestSigner(machineID: vectors.machineID, key: key)
            let signed = try signer.sign(
                HTTPRequest(method: request.method, path: target, body: bytes(request.body)),
                created: request.created, nonce: request.nonce)

            #expect(signed.headers["Hubloo-Machine"] == vectors.machineID)
            #expect(signed.headers["Content-Digest"] == request.contentDigest)
            #expect(signed.headers["Signature-Input"] == request.signatureInput)
            let base = RequestSigner.signatureBase(
                method: request.method, target: target, machineID: vectors.machineID,
                contentDigest: request.contentDigest,
                parameters: RequestSigner.signatureParameters(
                    created: request.created, nonce: request.nonce, keyID: key.keyID))
            #expect(base == request.signatureBase)

            let publicKey = key.privateKey.publicKey
            #expect(publicKey.isValidSignature(try signature(of: request.signature), of: Data(base.utf8)))
            #expect(
                publicKey.isValidSignature(
                    try signature(of: try #require(signed.headers["Signature"])), of: Data(base.utf8)))
        }
    }

    @Test func computesThePairingProofOfTheVectors() throws {
        let proof = RemoteProof.pairing(
            secret: try bytes(vectors.pairing.secret), codeID: vectors.pairing.codeID,
            serverKeyID: vectors.pairing.serverKeyID, personKeyID: vectors.pairing.personKeyID)

        #expect(proof == (try bytes(vectors.pairing.proof)))
    }

    @Test func checksTheProofOfTheHelloOfTheVectors() throws {
        let challenge = try #require(Data(base64URLEncoded: vectors.hello.challenge))
        let message = RemoteProof.helloMessage(challenge: challenge, machineID: vectors.machineID)
        let serverKey = try vectors.server.signingKey.publicKey

        #expect(Data(SHA256.hash(data: message)) == (try bytes(vectors.hello.digest)))
        #expect(
            RemoteProof.isValidHello(
                proof: try bytes(vectors.hello.serverProof), challenge: challenge, machineID: vectors.machineID,
                serverKey: serverKey))
        #expect(
            !RemoteProof.isValidHello(
                proof: try bytes(vectors.hello.serverProof), challenge: challenge, machineID: "mch_another",
                serverKey: serverKey))
    }

    @Test func provesANewKeyAsTheVectorsDo() throws {
        let newKey = try vectors.newPersonKey.personKey
        let userID = vectors.addKey.userID
        let message = RemoteProof.addKeyMessage(machineID: vectors.machineID, userID: userID, keyID: newKey.keyID)
        let publicKey = newKey.privateKey.publicKey

        #expect(newKey.keyID == vectors.addKey.keyID)
        #expect(Data(SHA256.hash(data: message)) == (try bytes(vectors.addKey.digest)))
        #expect(publicKey.isValidSignature(try bytes(vectors.addKey.proof), of: message))
        let proof = try RemoteProof.addKey(machineID: vectors.machineID, userID: userID, newKey: newKey)
        #expect(publicKey.isValidSignature(proof, of: message))
    }

    @Test func checksTheSignatureOfTheSealingKeyOfTheVectors() throws {
        let keys = try vectors.server.keys
        let signingKey = try P256.Signing.PublicKey(derRepresentation: keys.signingPublicKey)

        #expect(
            signingKey.isValidSignature(
                keys.sealingKeySignature, of: RemoteProof.sealingKeyMessage(sealingPublicKey: keys.sealingPublicKey)))
        #expect(!signingKey.isValidSignature(keys.sealingKeySignature, of: keys.sealingPublicKey))
    }

    @Test func signsTheVectorsWithAPercentEncodedQueryAsSent() throws {
        let request = try #require(vectors.signedRequests.first { $0.query.contains("%") })

        #expect(request.query == "path=%2FUsers%2Falan%20turing%2Fdev")
        #expect(request.signatureBase.contains("\"@query\": ?path=%2FUsers%2Falan%20turing%2Fdev\n"))
        let signed = try RequestSigner(machineID: vectors.machineID, key: vectors.person.personKey).sign(
            HTTPRequest(method: request.method, path: request.path + "?" + request.query),
            created: request.created, nonce: request.nonce)
        #expect(signed.headers["Signature-Input"] == request.signatureInput)
    }

    /// signature returns the bytes of a Signature header, hubloo=:<base64>:.
    private func signature(of header: String) throws -> Data {
        let prefix = "hubloo=:"
        #expect(header.hasPrefix(prefix) && header.hasSuffix(":"))
        return try bytes(String(header.dropFirst(prefix.count).dropLast()))
    }
}
