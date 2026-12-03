import Foundation
import Testing

@testable import Kit

@Suite struct PairingCodeTests {
    let vectors: RemoteVectors

    init() throws {
        vectors = try RemoteVectors.load()
    }

    @Test func readsTheCodeOfTheVectors() throws {
        let code = try Hubloo_V1_PairingCode(text: vectors.pairing.code)

        #expect(code.address == vectors.pairing.address)
        #expect(code.mode == .mtls)
        #expect(vectors.pairing.mode == "NETWORK_MODE_MTLS")
        #expect(code.networkMode == .mtls)
        #expect(code.serverKeyID == vectors.pairing.serverKeyID)
        #expect(code.codeID == vectors.pairing.codeID)
        #expect(code.secret == (try bytes(vectors.pairing.secret)))
    }

    @Test func writesTheCodeOfTheVectors() throws {
        var code = Hubloo_V1_PairingCode()
        code.address = vectors.pairing.address
        code.mode = .mtls
        code.serverKeyID = vectors.pairing.serverKeyID
        code.codeID = vectors.pairing.codeID
        code.secret = try bytes(vectors.pairing.secret)

        #expect(code.text == vectors.pairing.code)
    }

    @Test func readsACodePastedWithSpacesAround() throws {
        let code = try Hubloo_V1_PairingCode(text: "  \n" + vectors.pairing.code + "\n")

        #expect(code.codeID == vectors.pairing.codeID)
    }

    @Test func refusesWhatIsNotACodeOfThisVersion() throws {
        let valid = try Hubloo_V1_PairingCode(text: vectors.pairing.code)
        var texts = [
            "", "hubloo1:", "hubloo2:" + vectors.pairing.code.dropFirst("hubloo1:".count),
            "hubloo1:not base64url!", "hubloo1:" + String(repeating: "A", count: 5),
        ]
        for change in [
            { (code: inout Hubloo_V1_PairingCode) in code.mode = .unspecified },
            { $0.address = "http://100.96.140.41:7443" },
            { $0.address = "https://hubloo.example.com/path" },
            { $0.address = "" },
            { $0.serverKeyID = "" },
            { $0.codeID = "" },
            { $0.secret = Data(repeating: 1, count: 16) },
        ] {
            var code = valid
            change(&code)
            texts.append(code.text)
        }
        for text in texts {
            #expect(throws: RemoteMachineError.invalidPairingCode, "\(text)") { try Hubloo_V1_PairingCode(text: text) }
        }
    }

    @Test func readsTheAddressOfAMachine() throws {
        let direct = try NetworkAddress("https://100.96.140.41:7443")
        #expect(direct.host == "100.96.140.41")
        #expect(direct.port == 7443)
        #expect(direct.hostHeader == "100.96.140.41:7443")

        let behindCloudflare = try NetworkAddress("https://hubloo.example.com/")
        #expect(behindCloudflare.port == 443)
        #expect(behindCloudflare.hostHeader == "hubloo.example.com")

        let six = try NetworkAddress("https://[fd7a:115c::1]:7443")
        #expect(six.host == "fd7a:115c::1")
        #expect(six.hostHeader == "[fd7a:115c::1]:7443")

        for address in [
            "http://hubloo.example.com", "hubloo.example.com", "https://", "https://user@hubloo.example.com",
            "https://hubloo.example.com/v1", "https://hubloo.example.com?a=1", "https://hubloo.example.com:0",
        ] {
            #expect(throws: RemoteMachineError.invalidAddress, "\(address)") { try NetworkAddress(address) }
        }
    }
}
