import Foundation
import Kit
import Synchronization
import Testing

@testable import FeatureCore

/// KeyChanges records the settings a fake MachineAccess changes the key over, and answers as told.
final class KeyChanges: Sendable {
    let changes = Mutex<[AppSettings]>([])

    /// access changes the key as changeKey does, telling a change under way as isChangingKey says.
    func access(
        changeKey: @escaping @Sendable () throws -> KeyChange = { .done }, isChangingKey: Bool = false
    ) -> MachineAccess {
        MachineAccess(
            pair: { _, _ in throw CancellationError() },
            changeKey: { [self] settings in
                changes.withLock { $0.append(settings) }
                return try changeKey()
            },
            isChangingKey: { isChangingKey })
    }
}

private func network(_ id: String, _ name: String) -> MachineEntry {
    MachineEntry(
        id: id, name: name,
        transport: .network(NetworkMachine(address: "https://\(id):7443", mode: .mtls, serverKeyID: "k", userID: "u")))
}

@MainActor @Suite struct KeyChangeModelTests {
    let settings = PreviewFixtures.settingsModel()
    let keys = KeyChanges()

    private func machines() throws {
        try settings.update {
            $0.machines = [
                MachineEntry(id: "mac", name: "MacBook", transport: .localSocket(path: "/s")),
                network("turing", "Turing"), network("tesla", "Tesla"),
            ]
        }
    }

    @Test func changesTheKeyOnTheMachinesOfTheSettings() async throws {
        try machines()
        let model = KeyChangeModel()

        await model.change(with: keys.access(), in: settings)

        #expect(model.phase == .done)
        #expect(keys.changes.withLock { $0 } == [settings.settings])
        #expect(model.message() == nil)
    }

    @Test func namesTheMachinesTheChangeDidNotReach() async throws {
        try machines()
        let model = KeyChangeModel()
        let access = keys.access(changeKey: { .pending(machineIDs: ["tesla", "turing"]) })

        await model.change(with: access, in: settings)

        #expect(model.phase == .pending(["Tesla", "Turing"]))
        #expect(
            model.message(in: Locale(identifier: "en"))
                == "Not reached yet: Tesla and Turing. Your old key stays until they all have the new one.")
    }

    @Test func saysAChangeLeftUnderWay() async {
        let model = KeyChangeModel()
        await model.load(with: keys.access(isChangingKey: true))
        #expect(model.phase == .pending([]))
        #expect(model.message(in: Locale(identifier: "en")) == "A change of key hasn’t reached every machine yet.")

        let idle = KeyChangeModel()
        await idle.load(with: keys.access())
        #expect(idle.phase == .idle)
    }

    @Test func saysAChangeThatFailed() async throws {
        let model = KeyChangeModel()
        await model.change(
            with: keys.access(changeKey: { throw RemoteMachineError.noPersonKey }),
            in: settings)
        #expect(model.phase == .failed(.other))
        #expect(model.message(in: Locale(identifier: "en")) == "The key couldn’t be changed.")
    }

    @Test func goesOnWhenAMachineItDidNotReachComesLive() async throws {
        try machines()
        let model = KeyChangeModel()
        let outcomes = Mutex<[KeyChange]>([.pending(machineIDs: ["tesla"]), .done])
        let access = keys.access(changeKey: { outcomes.withLock { $0.isEmpty ? .done : $0.removeFirst() } })
        await model.change(with: access, in: settings)
        #expect(model.phase == .pending(["Tesla"]))

        // Another machine coming live changes nothing; the one waited for goes on with the change.
        await model.resume(live: ["turing"], with: access, in: settings)
        #expect(keys.changes.withLock { $0.count } == 1)
        await model.resume(live: ["turing", "tesla"], with: access, in: settings)
        #expect(keys.changes.withLock { $0.count } == 2)
        #expect(model.phase == .done)
        #expect(!model.isUnderWay)
    }

    @Test func goesOnWithAChangeLeftUnderWayOnceAMachineIsLive() async {
        let model = KeyChangeModel()
        let access = keys.access(isChangingKey: true)
        await model.load(with: access)
        #expect(model.isUnderWay)

        await model.resume(live: [], with: access, in: settings)
        #expect(keys.changes.withLock { $0.isEmpty })
        await model.resume(live: ["turing"], with: access, in: settings)
        #expect(keys.changes.withLock { $0.count } == 1)
        #expect(model.phase == .done)
    }

    @Test func saysPlainlyANewKeyNoKeychainKeeps() async {
        let model = KeyChangeModel()
        await model.change(
            with: keys.access(changeKey: { throw RemoteMachineError.keyNotKept }),
            in: settings)
        #expect(model.phase == .failed(.keyNotKept))
        #expect(model.message(in: Locale(identifier: "en"))?.contains("no keychain") == true)
    }

    @Test func namesNoMachineItCannotRead() async throws {
        try machines()
        let model = KeyChangeModel()
        await model.change(
            with: keys.access(changeKey: { .pending(machineIDs: [""]) }), in: settings)
        #expect(model.phase == .pending([]))
        #expect(model.message(in: Locale(identifier: "en")) == "A change of key hasn’t reached every machine yet.")
    }

    @Test func goesOnAtOnceWhenAMachineItWaitsForCameLiveWhileItRan() async throws {
        try machines()
        let model = KeyChangeModel()
        let live = Mutex<Set<String>>([])
        model.liveNow = { live.withLock { $0 } }
        let outcomes = Mutex<[KeyChange]>([.pending(machineIDs: ["tesla"]), .done])
        let access = keys.access(changeKey: {
            // Tesla comes live while the first run goes on without it.
            live.withLock { $0 = ["tesla"] }
            return outcomes.withLock { $0.isEmpty ? .done : $0.removeFirst() }
        })

        await model.change(with: access, in: settings)

        #expect(keys.changes.withLock { $0.count } == 2)
        #expect(model.phase == .done)
    }

    @Test func goesOnWhenAMachineLiveAsItRanComesBack() async throws {
        try machines()
        let model = KeyChangeModel()
        model.liveNow = { ["tesla"] }
        let outcomes = Mutex<[KeyChange]>([.pending(machineIDs: ["tesla"]), .done])
        let access = keys.access(changeKey: { outcomes.withLock { $0.isEmpty ? .done : $0.removeFirst() } })
        await model.change(with: access, in: settings)
        #expect(model.phase == .pending(["Tesla"]), "live as it ran, it refused the new key")

        await model.resume(live: ["tesla"], with: access, in: settings)
        #expect(keys.changes.withLock { $0.count } == 1, "nothing changed for it since")
        await model.resume(live: [], with: access, in: settings)
        await model.resume(live: ["tesla"], with: access, in: settings)
        #expect(keys.changes.withLock { $0.count } == 2)
        #expect(model.phase == .done)
    }
}
