import CryptoKit
import Foundation

/// SecretSealer seals the secrets of the settings of a session, and the pairing code of a tool, for
/// the sealing key of a service, so that they cross whatever stands between the app and the service,
/// Cloudflare included, unreadable (docs/remote.md): HPKE (RFC 9180) in base mode, DHKEM(P-256,
/// HKDF-SHA256), HKDF-SHA256 and AES-256-GCM, with the info "hubloo-session-secrets-v1" for the
/// secrets and "hubloo-tool-code-v1" for a code, and no additional data; the bytes are the
/// encapsulated key followed by the ciphertext.
public struct SecretSealer: Sendable {
    /// info binds the seal to the secrets of a session.
    static let info = Data("hubloo-session-secrets-v1".utf8)
    /// codeInfo binds the seal to the pairing code of a tool, so that the seal of a code never opens
    /// as the secrets of a session, nor the other way round.
    static let codeInfo = Data("hubloo-tool-code-v1".utf8)
    static let ciphersuite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

    let sealingKey: P256.KeyAgreement.PublicKey

    /// Creates the sealer of keys, the keys Machine.keys carries, once they are proven: the signing key
    /// must have the pinned key id (RemoteMachineError.serverKeyMismatch otherwise), and the sealing
    /// key must be signed by it (RemoteMachineError.invalidServerKeys otherwise).
    public init(keys: Hubloo_V1_ServerKeys, pinnedKeyID: String) throws(RemoteMachineError) {
        guard (try? KeyID.of(publicKeyDER: keys.signingPublicKey)) == pinnedKeyID,
            let signingKey = try? P256.Signing.PublicKey(derRepresentation: keys.signingPublicKey)
        else { throw .serverKeyMismatch }
        guard
            signingKey.isValidSignature(
                keys.sealingKeySignature,
                of: RemoteProof.sealingKeyMessage(sealingPublicKey: keys.sealingPublicKey)),
            let sealingKey = try? P256.KeyAgreement.PublicKey(derRepresentation: keys.sealingPublicKey)
        else { throw .invalidServerKeys }
        self.sealingKey = sealingKey
    }

    /// of returns the sealer of the keys machine gives (Machine.keys), once init(keys:pinnedKeyID:)
    /// proved them: pinnedKeyID is the key id pinned at pairing for a remote machine, and for the
    /// machine of the socket the one of the keys read first. It returns nil for a service without
    /// Machine.keys reached over its Unix socket, overSocket, the one service secrets go to in
    /// clear. Anything else throws, and nothing must go: RemoteMachineError.serverKeyMismatch for keys
    /// not pinned or another key id, RemoteMachineError.invalidServerKeys for a sealing key not
    /// signed, or a network listener without keys.
    public static func of(_ machine: Hubloo_V1_Machine, pinnedKeyID: String?, overSocket: Bool)
        throws(RemoteMachineError) -> SecretSealer?
    {
        guard machine.hasKeys else {
            guard overSocket else { throw .invalidServerKeys }
            return nil
        }
        guard let pinnedKeyID else { throw .serverKeyMismatch }
        return try SecretSealer(keys: machine.keys, pinnedKeyID: pinnedKeyID)
    }

    /// seal returns secrets sealed for the service.
    public func seal(_ secrets: Hubloo_V1_SessionSecrets) throws -> Data {
        try seal(try secrets.serializedData(), info: Self.info)
    }

    /// seal returns the pairing code of a tool sealed for the service: its text in UTF-8.
    public func seal(code: String) throws -> Data {
        try seal(Data(code.utf8), info: Self.codeInfo)
    }

    private func seal(_ plaintext: Data, info: Data) throws -> Data {
        var sender = try HPKE.Sender(recipientKey: sealingKey, ciphersuite: Self.ciphersuite, info: info)
        let ciphertext = try sender.seal(plaintext)
        return sender.encapsulatedKey + ciphertext
    }
}

extension SessionSnapshot {
    /// isSealed tells whether the secrets of the snapshot are sealed for a service.
    public var isSealed: Bool { !message.sealedSecrets.isEmpty }

    /// prepared returns the snapshot as a session created on machine sends it (docs/remote.md): its
    /// secrets sealed whenever the machine gives Machine.keys, once the key id of its signing key is
    /// pinnedKeyID and its sealing key is signed by it; in clear only to a service without
    /// Machine.keys reached over its Unix socket. pinnedKeyID is the key id pinned at pairing for a
    /// remote machine, and for the machine of the socket the one of the keys read first, which the
    /// caller pins (KeyID.of). Anything else throws, and no secret leaves:
    /// RemoteMachineError.serverKeyMismatch for keys not pinned or another key id,
    /// RemoteMachineError.invalidServerKeys for a sealing key not signed, or a network listener
    /// without keys.
    public func prepared(for machine: Hubloo_V1_Machine, pinnedKeyID: String?, overSocket: Bool) throws
        -> SessionSnapshot
    {
        guard let sealer = try SecretSealer.of(machine, pinnedKeyID: pinnedKeyID, overSocket: overSocket) else {
            return self
        }
        return try sealed(by: sealer)
    }

    /// sealed returns the snapshot with its secrets, the environment, the credentials and the
    /// settings.json of Claude Code, sealed by sealer in sealed_secrets, and none of them in clear: what
    /// a session created on a remote machine sends.
    public func sealed(by sealer: SecretSealer) throws -> SessionSnapshot {
        var secrets = Hubloo_V1_SessionSecrets()
        secrets.env = message.env
        secrets.credentials = message.credentials
        secrets.claudeSettingsJson = message.claudeSettingsJson
        var sealed = message
        sealed.env = [:]
        sealed.credentials = [:]
        sealed.claudeSettingsJson = ""
        sealed.sealedSecrets = try sealer.seal(secrets)
        return SessionSnapshot(sealed)
    }
}
