import CryptoKit
import Foundation
import Testing

@testable import Kit

@Suite struct RequestSignerTests {
    let key = PersonKey.generate()

    @Test func signsARequestNowWithAFreshNonceThatVerifies() throws {
        let signer = RequestSigner(
            machineID: "mch_01", key: key, now: { Date(timeIntervalSince1970: 1_764_769_200.9) },
            makeNonce: { Data(repeating: 0xFB, count: 16) })
        let signed = try signer.sign(
            HTTPRequest(method: "DELETE", path: "/v1/keys/abc?force=1", headers: ["Accept": "application/x-protobuf"]))

        let nonce = Data(repeating: 0xFB, count: 16).base64URLEncodedString()
        #expect(nonce == "-_v7-_v7-_v7-_v7-_v7-w")
        let parameters = RequestSigner.signatureParameters(created: 1_764_769_200, nonce: nonce, keyID: key.keyID)
        #expect(signed.headers["Signature-Input"] == "hubloo=" + parameters)
        #expect(signed.headers["Accept"] == "application/x-protobuf")
        #expect(signed.headers["Content-Digest"] == "sha-256=:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=:")
        let base = RequestSigner.signatureBase(
            method: "DELETE", target: "/v1/keys/abc?force=1", machineID: "mch_01",
            contentDigest: "sha-256=:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=:", parameters: parameters)
        let header = try #require(signed.headers["Signature"])
        let signature = try #require(Data(base64Encoded: String(header.dropFirst("hubloo=:".count).dropLast())))
        #expect(signature.count == 64)
        #expect(key.privateKey.publicKey.isValidSignature(signature, of: Data(base.utf8)))
    }

    @Test func eachSignatureTakesANewNonceOfSixteenBytes() throws {
        let signer = RequestSigner(machineID: "mch_01", key: key)
        let first = try signer.sign(HTTPRequest(method: "GET", path: "/v1/machine"))
        let second = try signer.sign(HTTPRequest(method: "GET", path: "/v1/machine"))

        let nonces = try [first, second].map { request in
            let input = try #require(request.headers["Signature-Input"])
            let nonce = try #require(input.firstMatch(of: /nonce="([^"]+)"/)).1
            return try #require(Data(base64URLEncoded: String(nonce)))
        }
        #expect(nonces.map(\.count) == [16, 16])
        #expect(nonces[0] != nonces[1])
    }

    @Test func replacesTheHeadersItWritesWhateverTheirCase() throws {
        let signer = RequestSigner(machineID: "mch_02", key: key)
        let signed = try signer.sign(
            HTTPRequest(
                method: "POST", path: "/v1/sessions",
                headers: ["hubloo-machine": "mch_01", "signature": "forged", "content-digest": "sha-256=::"],
                body: Data("{}".utf8)))

        #expect(signed.headers.keys.filter { $0.lowercased() == "hubloo-machine" } == ["Hubloo-Machine"])
        #expect(signed.headers["Hubloo-Machine"] == "mch_02")
        #expect(signed.headers.keys.filter { $0.lowercased() == "signature" } == ["Signature"])
        #expect(signed.headers["Content-Digest"] == RequestSigner.contentDigest(of: Data("{}".utf8)))
    }

    @Test func splitsThePathFromTheQueryAsSent() {
        #expect(RequestSigner.split("/v1/sessions") == ("/v1/sessions", "?"))
        #expect(RequestSigner.split("/v1/sessions?") == ("/v1/sessions", "?"))
        #expect(RequestSigner.split("/v1/search?query=a%3Fb&limit=2") == ("/v1/search", "?query=a%3Fb&limit=2"))
    }

    @Test func readsAndWritesBase64URL() {
        #expect(Data([0xFB, 0xFF]).base64URLEncodedString() == "-_8")
        #expect(Data(base64URLEncoded: "-_8") == Data([0xFB, 0xFF]))
        #expect(Data(base64URLEncoded: "-_8=") == Data([0xFB, 0xFF]))
        #expect(Data(base64URLEncoded: "+/8") == nil)
        #expect(Data(base64URLEncoded: "abcde") == nil)
        #expect(Data(base64URLEncoded: "") == Data())
    }

    @Test func aPersonKeyNeverShowsItsPrivateKey() {
        let shown = [
            String(describing: key), String(reflecting: key), "\(Mirror(reflecting: key).children.map(\.value))",
        ]
        for text in shown {
            #expect(text.contains(key.keyID))
            #expect(!text.contains(key.rawRepresentation.base64EncodedString()))
            #expect(!text.contains("PrivateKey"))
        }
    }
}
