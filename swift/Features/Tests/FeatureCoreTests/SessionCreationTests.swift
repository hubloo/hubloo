import FeatureTesting
import Foundation
import Kit
import Testing

@testable import FeatureCore

private let now = Date(timeIntervalSince1970: 1_000_000)

/// A machine reached through the network, at address.
private func network(_ id: String, _ name: String, address: String = "https://10.0.0.1:7443") -> MachineEntry {
    MachineEntry(
        id: id, name: name,
        transport: .network(NetworkMachine(address: address, mode: .mtls, serverKeyID: "key-\(id)", userID: "usr_1")))
}

private func session(_ id: String, on machineID: String) -> Hubloo_V1_Session {
    var session = PreviewFixtures.session(id, id, cwd: "/\(id)", state: .done, now: now)
    session.machineID = machineID
    return session
}

/// The sessions the app creates, and relaunches, go to this Mac alone until their secrets are sealed
/// for the machines of the network as they are created.
@MainActor @Suite struct SessionCreationTests {
    let store = Store()
    let settings = PreviewFixtures.settingsModel()
    let machines = FakeMachines()

    private func stop() async {
        for machineID in store.connectionStates.keys { await store.disconnect(machine: machineID) }
    }

    @Test func createsSessionsOnThisMacAlone() async throws {
        // A machine of the network waits for the secrets of a session to be sealed for it.
        machines.serve("mac")
        try settings.update { $0.machines = [network("turing", "Turing")] }
        let connections = MachineConnections(store: store, settings: settings)
        await connections.connectLocal(through: machines.link("mac"))

        #expect(connections.canCreateSessions(on: "mac"))
        #expect(!connections.canCreateSessions(on: "turing"))
        // A new chat beside a chat of the network starts on this Mac, where it may be created.
        let beside = MachineConnections.draftPlace(machineID: "turing", folder: "/srv/api", connections: connections)
        #expect(beside.machineID == nil && beside.folder == nil)
        let here = MachineConnections.draftPlace(machineID: "mac", folder: "/Users/me/api", connections: connections)
        #expect(here.machineID == "mac" && here.folder == "/Users/me/api")
        let alone = MachineConnections.draftPlace(machineID: "turing", folder: "/srv/api", connections: nil)
        #expect(alone.machineID == "turing")
        await stop()
    }

    @Test func relaunchesAnImportedSessionOnThisMacAlone() async throws {
        // A relaunch sends the secrets of the user, which leave in clear until they are sealed.
        let store = Store(
            snapshot: StoreSnapshot(machines: [
                "mac": .init(sessions: [session("s1", on: "mac")]),
                "turing": .init(sessions: [session("t1", on: "turing")]),
            ]))
        try settings.update { $0.machines = [network("turing", "Turing")] }
        machines.serve("mac", sessions: [session("s1", on: "mac")])
        let connections = MachineConnections(store: store, settings: settings)
        await connections.connectLocal(through: machines.link("mac"))

        #expect(connections.canRelaunch("s1"))
        #expect(!connections.canRelaunch("t1"))
        #expect(!connections.canRelaunch("unknown"), "a session not held yet may come from a machine of the network")
        await store.disconnect(machine: "mac")
    }
}
