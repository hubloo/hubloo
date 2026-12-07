import CryptoKit
import Foundation
import Testing

@testable import Kit

@Suite struct SecretSealerTests {
    let vectors: RemoteVectors

    init() throws {
        vectors = try RemoteVectors.load()
    }

    @Test func opensTheSealedSecretsOfTheVectors() throws {
        let sealed = try bytes(vectors.sealedSecrets.sealed)

        let plaintext = try open(sealed)

        #expect(vectors.sealedSecrets.info == "hubloo-session-secrets-v1")
        #expect(plaintext == (try bytes(vectors.sealedSecrets.plaintext)))
        let secrets = try Hubloo_V1_SessionSecrets(serializedBytes: plaintext)
        #expect(secrets.env == vectors.sealedSecrets.env)
        #expect(secrets.credentials == vectors.sealedSecrets.credentials)
        #expect(secrets.claudeSettingsJson == vectors.sealedSecrets.claudeSettingsJSON)
    }

    @Test func sealsWhatTheSealingKeyOpens() throws {
        let sealer = try SecretSealer(keys: try vectors.server.keys, pinnedKeyID: vectors.server.signingKeyID)
        var secrets = Hubloo_V1_SessionSecrets()
        secrets.env = vectors.sealedSecrets.env
        secrets.credentials = vectors.sealedSecrets.credentials
        secrets.claudeSettingsJson = vectors.sealedSecrets.claudeSettingsJSON

        let sealed = try sealer.seal(secrets)

        #expect(sealed.count == 65 + (try secrets.serializedData()).count + 16)
        #expect(try Hubloo_V1_SessionSecrets(serializedBytes: open(sealed)) == secrets)
        #expect(try sealer.seal(secrets) != sealed)
    }

    @Test func refusesKeysThatAreNotThePinnedOnes() throws {
        let keys = try vectors.server.keys
        #expect(throws: RemoteMachineError.serverKeyMismatch) {
            try SecretSealer(keys: keys, pinnedKeyID: vectors.person.keyID)
        }

        var unsigned = keys
        unsigned.sealingKeySignature = try P256.Signing.PrivateKey().signature(
            for: RemoteProof.sealingKeyMessage(sealingPublicKey: keys.sealingPublicKey)
        ).rawRepresentation
        #expect(throws: RemoteMachineError.invalidServerKeys) {
            try SecretSealer(keys: unsigned, pinnedKeyID: vectors.server.signingKeyID)
        }

        var unprefixed = keys
        unprefixed.sealingKeySignature = try vectors.server.signingKey.signature(for: keys.sealingPublicKey)
            .rawRepresentation
        #expect(throws: RemoteMachineError.invalidServerKeys) {
            try SecretSealer(keys: unprefixed, pinnedKeyID: vectors.server.signingKeyID)
        }

        var swapped = keys
        swapped.sealingPublicKey = P256.KeyAgreement.PrivateKey().publicKey.derRepresentation
        #expect(throws: RemoteMachineError.invalidServerKeys) {
            try SecretSealer(keys: swapped, pinnedKeyID: vectors.server.signingKeyID)
        }
        #expect(throws: RemoteMachineError.serverKeyMismatch) {
            try SecretSealer(keys: Hubloo_V1_ServerKeys(), pinnedKeyID: vectors.server.signingKeyID)
        }
    }

    @Test func sealsTheSecretsOfASnapshotAndLeavesNoneInClear() throws {
        var settings = AppSettings()
        settings.claude.baseURL = "https://gateway.example"
        let snapshot = SessionSettingsBuilder.build(
            from: settings,
            secrets: SessionSecrets(
                anthropicAPIKey: "sk-ant-test", gitHubToken: "gho_test", claudeSettingsJSON: #"{"model":"opus"}"#))
        let sealer = try SecretSealer(keys: try vectors.server.keys, pinnedKeyID: vectors.server.signingKeyID)

        let sealed = try snapshot.sealed(by: sealer)

        #expect(!snapshot.isSealed)
        #expect(sealed.isSealed)
        #expect(sealed.message.env.isEmpty)
        #expect(sealed.message.credentials.isEmpty)
        #expect(sealed.message.claudeSettingsJson.isEmpty)
        #expect(sealed.model == snapshot.model)
        #expect(sealed.permissionMode == snapshot.permissionMode)
        let opened = try Hubloo_V1_SessionSecrets(serializedBytes: open(sealed.message.sealedSecrets))
        #expect(opened.env == snapshot.message.env)
        #expect(opened.env["ANTHROPIC_API_KEY"] == "sk-ant-test")
        #expect(opened.credentials == ["github": "gho_test"])
        #expect(opened.claudeSettingsJson == #"{"model":"opus"}"#)
        #expect(!sealed.description.contains("sk-ant-test"))
    }

    @Test func sealsForAMachineWithKeysOnTheSocketToo() throws {
        let snapshot = SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets(anthropicAPIKey: "sk"))
        var machine = Hubloo_V1_Machine()
        machine.keys = try vectors.server.keys

        for overSocket in [true, false] {
            let prepared = try snapshot.prepared(
                for: machine, pinnedKeyID: vectors.server.signingKeyID, overSocket: overSocket)
            #expect(prepared.isSealed)
            #expect(prepared.message.env.isEmpty)
            #expect(
                try Hubloo_V1_SessionSecrets(serializedBytes: open(prepared.message.sealedSecrets)).env[
                    "ANTHROPIC_API_KEY"] == "sk")
        }
    }

    @Test func sendsNoSecretToAMachineWhoseKeysAreNotProven() throws {
        let snapshot = SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets(anthropicAPIKey: "sk"))
        var machine = Hubloo_V1_Machine()
        machine.keys = try vectors.server.keys

        #expect(throws: RemoteMachineError.serverKeyMismatch) {
            try snapshot.prepared(for: machine, pinnedKeyID: vectors.person.keyID, overSocket: true)
        }
        #expect(throws: RemoteMachineError.serverKeyMismatch) {
            try snapshot.prepared(for: machine, pinnedKeyID: nil, overSocket: true)
        }
        machine.keys.sealingKeySignature = Data(repeating: 1, count: 64)
        #expect(throws: RemoteMachineError.invalidServerKeys) {
            try snapshot.prepared(for: machine, pinnedKeyID: vectors.server.signingKeyID, overSocket: true)
        }
    }

    @Test func sendsSecretsInClearOnlyToAServiceWithoutKeysOverTheSocket() throws {
        let snapshot = SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets(anthropicAPIKey: "sk"))

        let prepared = try snapshot.prepared(for: Hubloo_V1_Machine(), pinnedKeyID: nil, overSocket: true)

        #expect(prepared == snapshot)
        #expect(throws: RemoteMachineError.invalidServerKeys) {
            try snapshot.prepared(for: Hubloo_V1_Machine(), pinnedKeyID: "k", overSocket: false)
        }
    }

    @Test func sealsAToolCodeThatOpensUnderItsOwnInfoAlone() throws {
        let sealer = try SecretSealer(keys: try vectors.server.keys, pinnedKeyID: vectors.server.signingKeyID)

        let sealed = try sealer.seal(code: "remember1:CgRjb2Rl")

        #expect(try open(sealed, info: "hubloo-tool-code-v1") == Data("remember1:CgRjb2Rl".utf8))
        #expect(throws: (any Error).self, "never opens as the secrets of a session") {
            try open(sealed)
        }
        #expect(try sealer.seal(code: "remember1:CgRjb2Rl") != sealed)
    }

    @Test func sealsTheCodeOfAJoinForAMachineWithKeysOnTheSocketToo() throws {
        var machine = Hubloo_V1_Machine()
        machine.keys = try vectors.server.keys

        for overSocket in [true, false] {
            let request = try Hubloo_V1_JoinToolRequest(
                name: "remember", code: "remember1:CgRjb2Rl", for: machine, pinnedKeyID: vectors.server.signingKeyID,
                overSocket: overSocket)
            #expect(request.name == "remember")
            #expect(request.code.isEmpty, "no code in clear")
            #expect(try open(request.sealedCode, info: "hubloo-tool-code-v1") == Data("remember1:CgRjb2Rl".utf8))
        }
    }

    @Test func sendsTheCodeOfAJoinInClearOnlyToAServiceWithoutKeysOverTheSocket() throws {
        let request = try Hubloo_V1_JoinToolRequest(
            name: "remember", code: "remember1:CgRjb2Rl", for: Hubloo_V1_Machine(), pinnedKeyID: nil, overSocket: true)

        #expect(request.code == "remember1:CgRjb2Rl")
        #expect(request.sealedCode.isEmpty)
        #expect(throws: RemoteMachineError.invalidServerKeys) {
            try Hubloo_V1_JoinToolRequest(
                name: "remember", code: "c", for: Hubloo_V1_Machine(), pinnedKeyID: "k", overSocket: false)
        }
    }

    @Test func sendsNoCodeOfAJoinToAMachineWhoseKeysAreNotProven() throws {
        var machine = Hubloo_V1_Machine()
        machine.keys = try vectors.server.keys

        for pinned in [vectors.person.keyID, nil] {
            #expect(throws: RemoteMachineError.serverKeyMismatch) {
                try Hubloo_V1_JoinToolRequest(
                    name: "remember", code: "c", for: machine, pinnedKeyID: pinned, overSocket: true)
            }
        }
        machine.keys.sealingKeySignature = Data(repeating: 1, count: 64)
        #expect(throws: RemoteMachineError.invalidServerKeys) {
            try Hubloo_V1_JoinToolRequest(
                name: "remember", code: "c", for: machine, pinnedKeyID: vectors.server.signingKeyID, overSocket: true)
        }
    }

    /// open opens sealed with the sealing key of the vectors, as the service does, under info, the
    /// one of the secrets of a session when nil.
    private func open(_ sealed: Data, info: String? = nil) throws -> Data {
        let key = try P256.KeyAgreement.PrivateKey(derRepresentation: bytes(vectors.server.sealingPrivateKeyPKCS8))
        var recipient = try HPKE.Recipient(
            privateKey: key, ciphersuite: .P256_SHA256_AES_GCM_256,
            info: Data((info ?? vectors.sealedSecrets.info).utf8), encapsulatedKey: sealed.prefix(65))
        return try recipient.open(sealed.dropFirst(65))
    }
}
