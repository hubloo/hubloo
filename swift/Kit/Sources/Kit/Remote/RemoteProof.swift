import CryptoKit
import Foundation

/// RemoteProof computes and checks the proofs of docs/remote.md: of a pairing code, of the service in
/// the Hello of its stream, and of a new key of the person.
enum RemoteProof {
    /// pairing is the proof that the app knows the secret of a pairing code, which never travels:
    /// the HMAC-SHA256 by the secret of "hubloo-pair-v1" ‖ code id ‖ key id of the service ‖ key id
    /// of the person.
    static func pairing(secret: Data, codeID: String, serverKeyID: String, personKeyID: String) -> Data {
        let message = Data(("hubloo-pair-v1" + codeID + serverKeyID + personKeyID).utf8)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: secret)))
    }

    /// helloMessage is what the signing key of the service signs in the Hello of a stream opened with
    /// challenge, for the machine machineID: "hubloo-hello-v1" ‖ challenge ‖ machine id.
    static func helloMessage(challenge: Data, machineID: String) -> Data {
        Data("hubloo-hello-v1".utf8) + challenge + Data(machineID.utf8)
    }

    /// isValidHello tells whether proof, Hello.server_proof, is the signature by serverKey of the
    /// Hello of a stream opened with challenge for machineID.
    static func isValidHello(
        proof: Data, challenge: Data, machineID: String, serverKey: P256.Signing.PublicKey
    ) -> Bool {
        serverKey.isValidSignature(proof, of: helloMessage(challenge: challenge, machineID: machineID))
    }

    /// sealingKeyMessage is what the signing key of the service signs to vouch for its sealing key:
    /// "hubloo-sealing-key-v1" ‖ the DER of the sealing key.
    static func sealingKeyMessage(sealingPublicKey: Data) -> Data {
        Data("hubloo-sealing-key-v1".utf8) + sealingPublicKey
    }

    /// addKeyMessage is what a new key of the person signs to prove it is held, for the person userID
    /// on the machine machineID: "hubloo-add-key-v1" ‖ machine id ‖ id of the person ‖ its key id.
    static func addKeyMessage(machineID: String, userID: String, keyID: String) -> Data {
        Data(("hubloo-add-key-v1" + machineID + userID + keyID).utf8)
    }

    /// addKey is the proof of possession of newKey that POST /v1/keys carries for the person userID
    /// on machineID.
    static func addKey(machineID: String, userID: String, newKey: PersonKey) throws -> Data {
        try newKey.sign(addKeyMessage(machineID: machineID, userID: userID, keyID: newKey.keyID))
    }
}
