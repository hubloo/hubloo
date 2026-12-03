import Foundation

/// RemoteMachineError is what can go wrong reaching a machine through its network listener
/// (docs/remote.md). It never carries a key, a secret or a code.
public enum RemoteMachineError: Error, Equatable {
    /// invalidKey says bytes are not the DER of a P-256 public key, or of its private key.
    case invalidKey
    /// invalidAddress says the address of a machine is not an https URL of a host, without a path.
    case invalidAddress
    /// invalidPairingCode says a text is not a pairing code this app reads.
    case invalidPairingCode
    /// serverKeyMismatch says the machine does not hold the key pinned at pairing: its TLS certificate,
    /// or the signing key of Machine.keys, has another key id.
    case serverKeyMismatch
    /// serverProofMismatch says the Hello of the stream does not carry a proof by the pinned key.
    case serverProofMismatch
    /// invalidServerKeys says Machine.keys is missing, or its sealing key is not signed by its signing
    /// key.
    case invalidServerKeys
    /// noPersonKey says the person has no key yet: nothing was paired from this account.
    case noPersonKey
    /// keyNotKept says no keychain takes the key of the person: a key made now would be gone at the
    /// next launch, and with it the machines paired with it.
    case keyNotKept
    /// keyRefused says the machine refuses every key the person holds: revoked, or the person removed
    /// from the machine. Pairing again gives them a key.
    case keyRefused
}
