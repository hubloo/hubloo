import CryptoKit
import Foundation
import Security

/// TLSIdentity makes the identity a P-256 key presents in TLS: a self-signed certificate of the key,
/// made on the spot, and the key itself, held in memory.
///
/// The key of the person lives in the iCloud Keychain as the bytes of a key, not as an identity, and
/// each device makes its own certificate: the service looks at nothing but its public key. Nothing of
/// the identity is written to a keychain: SecIdentityCreate pairs a certificate with a SecKey made
/// from the bytes of the key, which Network.framework signs the handshake with.
enum TLSIdentity {
    /// Usage is what a certificate is for, written in its extended key usage.
    enum Usage {
        case client, server
    }

    /// make returns the identity of key for usage.
    static func make(_ key: P256.Signing.PrivateKey, usage: Usage = .client) throws(RemoteMachineError) -> SecIdentity {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256,
        ]
        guard
            let secKey = SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, nil),
            let der = try? SelfSignedCertificate.der(of: key, usage: usage),
            let certificate = SecCertificateCreateWithData(nil, der as CFData),
            let identity = SecIdentityCreate(nil, certificate, secKey)
        else { throw .invalidKey }
        return identity
    }
}

/// SelfSignedCertificate writes the X.509 certificate of a P-256 key, signed by the key itself
/// (RFC 5280). It is the same for a key whatever the day: its serial comes from the key, and it is
/// valid from 2025 to the end of time, so nothing about it ever expires.
enum SelfSignedCertificate {
    /// der returns the DER of the certificate of key for usage.
    static func der(of key: P256.Signing.PrivateKey, usage: TLSIdentity.Usage) throws -> Data {
        let publicKey = key.publicKey.derRepresentation
        var serial = Data(SHA256.hash(data: publicKey).prefix(16))
        serial[serial.startIndex] = serial[serial.startIndex] & 0x7F | 0x40
        let name = DER.sequence([DER.set([DER.sequence([DER.oid(OID.commonName), DER.utf8String("hubloo")])])])
        let signatureAlgorithm = DER.sequence([DER.oid(OID.ecdsaWithSHA256)])
        let keyUsage = DER.sequence([
            DER.oid(OID.keyUsage), DER.boolean(true),
            // digitalSignature, the first bit: one byte, its 7 low bits unused.
            DER.octetString(DER.tlv(0x03, Data([0x07, 0x80]))),
        ])
        let extendedKeyUsage = DER.sequence([
            DER.oid(OID.extendedKeyUsage),
            DER.octetString(DER.sequence([DER.oid(usage == .client ? OID.clientAuth : OID.serverAuth)])),
        ])
        let tbs = DER.sequence([
            DER.explicit(0, DER.integer(Data([2]))),
            DER.integer(serial),
            signatureAlgorithm,
            name,
            DER.sequence([DER.tlv(0x17, Data("250101000000Z".utf8)), DER.tlv(0x18, Data("99991231235959Z".utf8))]),
            name,
            publicKey,
            DER.explicit(3, DER.sequence([keyUsage, extendedKeyUsage])),
        ])
        let signature = try key.signature(for: tbs).derRepresentation
        return DER.sequence([tbs, signatureAlgorithm, DER.bitString(signature)])
    }

    /// OID holds the object identifiers of the certificate.
    private enum OID {
        static let commonName: [UInt] = [2, 5, 4, 3]
        static let ecdsaWithSHA256: [UInt] = [1, 2, 840, 10045, 4, 3, 2]
        static let keyUsage: [UInt] = [2, 5, 29, 15]
        static let extendedKeyUsage: [UInt] = [2, 5, 29, 37]
        static let serverAuth: [UInt] = [1, 3, 6, 1, 5, 5, 7, 3, 1]
        static let clientAuth: [UInt] = [1, 3, 6, 1, 5, 5, 7, 3, 2]
    }
}

/// DER writes the few types of ASN.1 a certificate needs, in DER.
enum DER {
    static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        var data = Data([tag])
        if content.count < 0x80 {
            data.append(UInt8(content.count))
        } else {
            let length = withUnsafeBytes(of: UInt32(content.count).bigEndian) { Data($0) }.drop { $0 == 0 }
            data.append(0x80 | UInt8(length.count))
            data.append(contentsOf: length)
        }
        return data + content
    }

    static func sequence(_ parts: [Data]) -> Data { tlv(0x30, parts.reduce(Data(), +)) }

    static func set(_ parts: [Data]) -> Data { tlv(0x31, parts.reduce(Data(), +)) }

    static func boolean(_ value: Bool) -> Data { tlv(0x01, Data([value ? 0xFF : 0x00])) }

    /// integer writes the unsigned big-endian bytes as a positive INTEGER.
    static func integer(_ bytes: Data) -> Data {
        var bytes = Data(bytes.drop { $0 == 0 })
        if bytes.first.map({ $0 & 0x80 != 0 }) ?? true { bytes.insert(0, at: 0) }
        return tlv(0x02, bytes)
    }

    static func bitString(_ bytes: Data) -> Data { tlv(0x03, Data([0]) + bytes) }

    static func octetString(_ bytes: Data) -> Data { tlv(0x04, bytes) }

    static func utf8String(_ text: String) -> Data { tlv(0x0C, Data(text.utf8)) }

    static func explicit(_ number: UInt8, _ content: Data) -> Data { tlv(0xA0 | number, content) }

    static func oid(_ arcs: [UInt]) -> Data {
        var content = Data([UInt8(arcs[0] * 40 + arcs[1])])
        for arc in arcs.dropFirst(2) {
            var groups = [UInt8(arc & 0x7F)]
            var rest = arc >> 7
            while rest > 0 {
                groups.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
                rest >>= 7
            }
            content.append(contentsOf: groups)
        }
        return tlv(0x06, content)
    }
}
