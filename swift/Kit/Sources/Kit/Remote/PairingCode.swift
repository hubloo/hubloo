import Foundation

/// The text of a pairing code (docs/remote.md): "hubloo1:" then the base64url, without padding, of a
/// PairingCode.
extension Hubloo_V1_PairingCode {
    /// textPrefix starts the text of every code of this version.
    static let textPrefix = "hubloo1:"

    /// Reads the text of a code, as `hubloo pair` shows it, spaces and line breaks around it left out.
    /// It throws RemoteMachineError.invalidPairingCode for a text that is not a code this app reads:
    /// another version, an address that is not https, an unknown mode, or a part missing.
    public init(text: String) throws(RemoteMachineError) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(Self.textPrefix),
            let bytes = Data(base64URLEncoded: String(text.dropFirst(Self.textPrefix.count))),
            let code = try? Hubloo_V1_PairingCode(serializedBytes: bytes)
        else { throw .invalidPairingCode }
        guard code.networkMode != nil, (try? NetworkAddress(code.address)) != nil, !code.serverKeyID.isEmpty,
            !code.codeID.isEmpty, code.secret.count == 32
        else { throw .invalidPairingCode }
        self = code
    }

    /// text is the code as `hubloo pair` shows it.
    public var text: String {
        Self.textPrefix + ((try? serializedData()) ?? Data()).base64URLEncodedString()
    }

    /// networkMode is the mode of the code, nil for one this app does not know.
    var networkMode: NetworkMode? {
        switch mode {
        case .mtls: .mtls
        case .cloudflare: .cloudflare
        default: nil
        }
    }
}
