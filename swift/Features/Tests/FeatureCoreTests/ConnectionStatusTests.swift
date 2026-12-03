import DesignSystem
import FeatureCore
import Kit
import Testing

@Suite struct ConnectionStatusTests {
    private func machine(versions: [String]) -> Hubloo_V1_Machine {
        .with { $0.apiVersions = versions }
    }

    @Test func readsTheStateOfTheConnection() {
        let current = machine(versions: ["v1"])
        #expect(ConnectionStatus.of(.live, machine: current) == .live)
        #expect(ConnectionStatus.of(.connecting, machine: nil) == .connecting)
        #expect(ConnectionStatus.of(.offline, machine: current) == .offline)
    }

    @Test func showsOfflineOnlyOnceAFewAttemptsFailed() {
        // A service that restarts answers again within the first attempts.
        let before = ConnectionStatus.failuresBeforeOffline - 1
        #expect(ConnectionStatus.of(.reconnecting(attempt: 1, next: nil), machine: nil) == .connecting)
        #expect(ConnectionStatus.of(.reconnecting(attempt: before, next: nil), machine: nil) == .connecting)
        #expect(ConnectionStatus.of(.reconnecting(attempt: before + 1, next: nil), machine: nil) == .offline)
    }

    @Test func aMachineThatDoesNotProveItsKeySaysSoAtOnceOneThatRefusesTheKeyOnceItRepeats() {
        let once = ConnectionState.reconnecting(attempt: 1, next: nil)
        let again = ConnectionState.reconnecting(attempt: ConnectionStatus.refusalsBeforeKeyRefused, next: nil)
        #expect(ConnectionStatus.of(again, machine: nil, failure: .keyRefused) == .keyRefused)
        #expect(ConnectionStatus.of(.connecting, machine: nil, failure: .untrusted) == .untrusted)
        #expect(ConnectionStatus.of(once, machine: nil, failure: .unreachable) == .connecting)
        #expect(ConnectionStatus.of(.live, machine: nil, failure: .keyRefused) == .live)
        #expect(ConnectionStatus.of(.live, machine: nil, failure: .untrusted) == .live)
        // A TLS connection reset once reads as a refusal: pairing again is asked once it repeats.
        #expect(ConnectionStatus.of(once, machine: nil, failure: .keyRefused) == .connecting)
        #expect(ConnectionStatus.of(.connecting, machine: nil, failure: .keyRefused) == .connecting)
    }

    @Test func aServiceThatDoesNotSpeakTheAPIIsOutOfDate() {
        #expect(ConnectionStatus.of(.live, machine: machine(versions: ["v0"])) == .outdated)
        #expect(ConnectionStatus.of(.reconnecting(attempt: 9, next: nil), machine: machine(versions: [])) == .outdated)
    }
}
