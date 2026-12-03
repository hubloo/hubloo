import CryptoKit
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import FeatureCore

/// The keys the app gives its windows (\.pinnedKeys) are those the connections of the machines pin:
/// the settings of a session on this Mac go sealed for the key its service showed first.
@MainActor @Suite struct PinnedKeysTests {
    /// keys are the keys of a service: its signing key vouches for its sealing key.
    private func keys() throws -> Hubloo_V1_ServerKeys {
        let signing = P256.Signing.PrivateKey()
        let sealing = P256.KeyAgreement.PrivateKey().publicKey.derRepresentation
        return try .with {
            $0.signingPublicKey = signing.publicKey.derRepresentation
            $0.sealingPublicKey = sealing
            $0.sealingKeySignature = try signing.signature(for: Data("hubloo-sealing-key-v1".utf8) + sealing)
                .rawRepresentation
        }
    }

    /// link is the service of this Mac, reached through its socket, giving keys.
    private func link(giving keys: Hubloo_V1_ServerKeys) -> MachineLink {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/machine",
            answer: Hubloo_V1_GetMachineResponse.with {
                $0.machine = .with {
                    $0.id = "mac"
                    $0.name = "Mac"
                    $0.apiVersions = ["v1"]
                    $0.keys = keys
                }
            })
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse())
        return MachineLink(
            client: ServiceClient(transport: LocalFakeTransport(transport)), stream: ScriptedStreamTransport())
    }

    @Test func theConnectionsOfTheMachinesSealForThisMacWithKeys() async throws {
        let suite = "PinnedKeysTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store()
        let connections = MachineConnections(
            store: store, settings: PreviewFixtures.settingsModel(), defaults: defaults)
        await connections.connectLocal(through: link(giving: try keys()))
        let snapshot = SessionSettingsBuilder.build(from: AppSettings(), secrets: SessionSecrets(anthropicAPIKey: "sk"))

        let pins: any PinnedKeys = connections
        let prepared = try await store.prepare(snapshot, for: "mac", pinnedKeyID: pins.pinnedKeyID(of: "mac"))

        #expect(prepared.isSealed, "sealed for the key this Mac showed first")
        await #expect(throws: RemoteMachineError.serverKeyMismatch, "a window given no keys sends nothing") {
            try await store.prepare(snapshot, for: "mac", pinnedKeyID: NoPinnedKeys().pinnedKeyID(of: "mac"))
        }
        await store.disconnect(machine: "mac")
    }
}
