import Composer
import FeatureCore
import Foundation
import Testing

@testable import Kit

@Suite struct ConnectionReadingTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let english = Locale(identifier: "en")

    @Test(arguments: [
        ConnectionState.live, .connecting, .offline, .reconnecting(attempt: 1, next: nil),
        .reconnecting(attempt: 1, next: Date(timeIntervalSinceReferenceDate: 800_000_000.5)),
    ])
    func showsNothingOfAConnectionLiveOrLostForAMoment(state: ConnectionState) {
        #expect(ConnectionReading(state, machineName: "Turing") == nil)
    }

    @Test func countsDownToTheNextTry() throws {
        let reading = try #require(ConnectionReading(.reconnecting(attempt: 3, next: now + 8), machineName: "Turing"))
        #expect(reading.text(at: now, locale: english) == "Turing unreachable · retry 3 in 8 s")
        #expect(reading.text(at: now + 1, locale: english) == "Turing unreachable · retry 3 in 7 s")
    }

    @Test func roundsTheSecondsLeftUp() throws {
        let reading = try #require(ConnectionReading(.reconnecting(attempt: 2, next: now + 8), machineName: "Turing"))
        #expect(reading.secondsLeft(at: now + 0.2) == 8)
        #expect(reading.secondsLeft(at: now + 7.9) == 1)
        #expect(reading.text(at: now + 7.5, locale: english) == "Turing unreachable · retry 2 in 1 s")
    }

    @Test func aTickOnTheEndOfASecondShowsTheSecondThatStarts() throws {
        let reading = try #require(ConnectionReading(.reconnecting(attempt: 2, next: now + 8), machineName: "Turing"))
        // A timeline lands on the end of a second give or take the rounding of dates.
        #expect(reading.secondsLeft(at: now + 3 - 0.000_001) == 5)
        #expect(reading.secondsLeft(at: now + 3 + 0.000_001) == 5)
    }

    @Test func saysTheTryIsUnderwayOnceItIsDue() throws {
        let waiting = try #require(ConnectionReading(.reconnecting(attempt: 4, next: now + 8), machineName: "Turing"))
        #expect(waiting.secondsLeft(at: now + 8) == nil)
        #expect(waiting.text(at: now + 8, locale: english) == "Turing unreachable · reconnecting…")
        #expect(waiting.text(at: now + 12, locale: english) == "Turing unreachable · reconnecting…")
        let trying = try #require(ConnectionReading(.reconnecting(attempt: 4, next: nil), machineName: "Turing"))
        #expect(trying.secondsLeft(at: now) == nil)
        #expect(trying.text(at: now, locale: english) == "Turing unreachable · reconnecting…")
    }

    @Test func theCountdownStartsAWholeNumberOfSecondsBeforeTheNextTry() throws {
        let reading = try #require(ConnectionReading(.reconnecting(attempt: 2, next: now + 8), machineName: "Turing"))
        #expect(reading.countdownStart(at: now + 0.3) == now)
        #expect(reading.countdownStart(at: now + 2.5) == now + 2)
        #expect(reading.countdownStart(at: now + 8) == nil)
        let trying = try #require(ConnectionReading(.reconnecting(attempt: 2, next: nil), machineName: "Turing"))
        #expect(trying.countdownStart(at: now) == nil)
    }
}

@MainActor
@Suite struct ComposerConnectionTests {
    private let store = Sessions.store(Sessions.session(state: .working))
    private let commands = RecordingCommands()

    private func model(settings: SettingsModel? = nil) -> ComposerModel {
        ComposerModel(sessionID: Sessions.id, store: store, commands: commands, settings: settings)
    }

    /// Makes the store tell that the stream of the machine of the session is lost, after attempt
    /// failures in a row.
    private func lose(attempt: Int, next: Date? = .now + 8) {
        store.apply(.state(.reconnecting(attempt: attempt, next: next)), from: PreviewFixtures.machineID)
    }

    @Test func aLostConnectionTakesThePlaceOfTheActivityLine() {
        let model = model()
        store.apply(
            .live(
                .with {
                    $0.sessionID = Sessions.id; $0.activity = .with { $0.phase = .thinking }
                }),
            from: PreviewFixtures.machineID)
        store.flushLive()
        #expect(model.activity != nil)
        #expect(model.connection == nil)

        lose(attempt: 1)
        #expect(model.connection == nil, "a single failure shows nothing")
        #expect(model.activity != nil)

        lose(attempt: 2)
        #expect(model.connection?.attempt == 2)
        #expect(model.activity == nil, "the activity would count on from what the machine said last")

        lose(attempt: 2, next: nil)
        #expect(model.connection?.next == nil)
        #expect(model.activity == nil)

        store.apply(.state(.live), from: PreviewFixtures.machineID)
        #expect(model.connection == nil)
        #expect(model.activity != nil)
    }

    @Test func namesTheMachineAsTheSettingsDo() throws {
        let settings = PreviewFixtures.settingsModel()
        try settings.update {
            $0.machines = [
                MachineEntry(id: PreviewFixtures.machineID, name: "Turing", transport: .localSocket(path: "/tmp/s"))
            ]
        }
        let model = model(settings: settings)
        lose(attempt: 2)
        #expect(
            model.connection?.machineName == "Turing", "a machine not reached yet goes by the name the settings hold")

        store.apply(
            .hello(
                .with {
                    $0.machine = .with {
                        $0.id = "mch_1"; $0.name = "turing.local"
                    }
                }),
            from: PreviewFixtures.machineID)
        #expect(model.connection?.machineName == "turing.local", "then by the name it gives itself")
    }

    @Test func retryReconnectsTheMachineOfTheSession() async {
        let model = model()
        lose(attempt: 3)

        await model.retryConnection()

        #expect(commands.commands == [.reconnect(machine: PreviewFixtures.machineID)])
    }
}
