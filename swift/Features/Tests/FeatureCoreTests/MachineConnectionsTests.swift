import CryptoKit
import DesignSystem
import FeatureTesting
import Foundation
import Kit
import Synchronization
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

/// Waits counts the waits between two questions to the service of this Mac.
private final class Waits: Sendable {
    let count = Mutex(0)
}

/// FakeMachines answers for the machines of a test: each link it makes is a service that names
/// itself, lists its sessions and opens a stream, and it records which machines it was asked to
/// reach, and how.
@MainActor
final class FakeMachines {
    private(set) var made: [(id: String, machine: NetworkMachine)] = []
    private var sessions: [String: [Hubloo_V1_Session]] = [:]

    func serve(_ machineID: String, sessions: [Hubloo_V1_Session] = []) {
        self.sessions[machineID] = sessions
    }

    /// link is the link of the machine machineID, its stream live once it said Hello; its service
    /// signs with the key of signingKey, the DER of its public key, when given.
    func link(_ machineID: String, name: String = "", signingKey: Data? = nil) -> MachineLink {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/machine",
            answer: Hubloo_V1_GetMachineResponse.with {
                $0.machine = .with {
                    $0.id = machineID
                    $0.name = name.isEmpty ? machineID : name
                    $0.apiVersions = ["v1"]
                    if let signingKey { $0.keys = .with { $0.signingPublicKey = signingKey } }
                }
            })
        transport.on(
            "GET", "/v1/sessions",
            answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = sessions[machineID] ?? [] })
        return MachineLink(client: ServiceClient(transport: transport), stream: ScriptedStreamTransport())
    }

    /// networkLink makes the link of a machine of the settings, recording it.
    var networkLink: MachineConnections.NetworkLink {
        { [self] machineID, machine in
            made.append((machineID, machine))
            return link(machineID)
        }
    }

    func madeIDs() -> [String] { made.map(\.id) }
}

@MainActor @Suite struct MachineConnectionsTests {
    let store = Store()
    let settings = PreviewFixtures.settingsModel()
    let machines = FakeMachines()

    private func stop(_ tasks: Task<Void, Never>...) async {
        for task in tasks { task.cancel() }
        for machineID in store.connectionStates.keys { await store.disconnect(machine: machineID) }
    }

    @Test func connectsThisMacAloneWhenTheListHoldsNoOtherMachine() async {
        machines.serve("mac", sessions: [session("s1", on: "mac")])
        let connections = MachineConnections(store: store, settings: settings)

        let following = Task { await connections.follow(through: machines.networkLink) }
        await connections.connectLocal(through: machines.link("mac"))
        await eventually("this Mac to be live") { store.connectionState(of: "mac") == .live }

        #expect(connections.localMachineID == "mac")
        #expect(connections.isLocalLive)
        #expect(Array(store.connectionStates.keys) == ["mac"])
        #expect(machines.madeIDs().isEmpty)
        #expect(store.session("s1") != nil)
        await stop(following)
    }

    @Test func connectsEveryMachineOfTheSettingsReachedThroughTheNetwork() async throws {
        machines.serve("turing", sessions: [session("t1", on: "turing")])
        machines.serve("tesla", sessions: [session("e1", on: "tesla")])
        try settings.update {
            $0.machines = [
                MachineEntry(id: "mac", name: "MacBook", transport: .localSocket(path: "/s")),
                network("turing", "Turing"), network("tesla", "Tesla", address: "https://10.0.0.2:7443"),
            ]
        }
        let connections = MachineConnections(store: store, settings: settings)

        let following = Task { await connections.follow(through: machines.networkLink) }
        await eventually("both machines to be live") {
            store.connectionState(of: "turing") == .live && store.connectionState(of: "tesla") == .live
        }

        #expect(Set(machines.madeIDs()) == ["turing", "tesla"])
        #expect(machines.made.first { $0.id == "tesla" }?.machine.address == "https://10.0.0.2:7443")
        #expect(store.session("t1") != nil && store.session("e1") != nil)
        #expect(store.connectionStates["mac"] == nil, "a socket in the settings is reached by connectLocal alone")
        await stop(following)
    }

    @Test func followsTheMachinesAddedAndRemovedWithoutTouchingThisMac() async throws {
        machines.serve("mac", sessions: [session("s1", on: "mac")])
        machines.serve("turing", sessions: [session("t1", on: "turing")])
        let connections = MachineConnections(store: store, settings: settings)
        let following = Task { await connections.follow(through: machines.networkLink) }
        await connections.connectLocal(through: machines.link("mac"))
        await eventually("this Mac to be live") { store.connectionState(of: "mac") == .live }

        // A machine added, here or on another device through iCloud.
        try settings.update { $0.machines.append(network("turing", "Turing")) }
        await eventually("the machine added to be live") { store.connectionState(of: "turing") == .live }
        #expect(store.session("t1") != nil)

        // A machine removed is disconnected, and what it showed leaves the app.
        try settings.update { $0.machines.removeAll { $0.id == "turing" } }
        await eventually("the machine removed to be forgotten") { store.connectionStates["turing"] == nil }
        #expect(store.session("t1") == nil)
        #expect(store.machineInfo["turing"] == nil)

        #expect(store.connectionState(of: "mac") == .live)
        #expect(store.session("s1") != nil)
        #expect(machines.madeIDs() == ["turing"])
        await stop(following)
    }

    @Test func reachesThisMacThroughItsSocketWhenTheSettingsReachItThroughTheNetwork() async throws {
        // The owner paired another device with the network port of this Mac: the settings, synced,
        // name it through the network too.
        machines.serve("mac")
        try settings.update { $0.machines = [network("mac", "MacBook"), network("turing", "Turing")] }
        let connections = MachineConnections(store: store, settings: settings)

        await connections.connectLocal(through: machines.link("mac"))
        let following = Task { await connections.follow(through: machines.networkLink) }
        await eventually("the other machine to be live") { store.connectionState(of: "turing") == .live }

        #expect(machines.madeIDs() == ["turing"])
        #expect(!connections.isRemote("mac"))
        #expect(connections.isRemote("turing"))
        await stop(following)
    }

    @Test func connectsAgainAMachinePairedAgainKeepingWhatItShowed() async throws {
        machines.serve("turing", sessions: [session("t1", on: "turing")])
        try settings.update { $0.machines = [network("turing", "Turing")] }
        let connections = MachineConnections(store: store, settings: settings)
        let following = Task { await connections.follow(through: machines.networkLink) }
        await eventually("the machine to be live") { store.connectionState(of: "turing") == .live }

        try settings.update { $0.machines = [network("turing", "Turing", address: "https://hubloo.example.com")] }
        await eventually("the machine to be reached the new way") { machines.made.count == 2 }

        #expect(machines.made.last?.machine.address == "https://hubloo.example.com")
        #expect(store.session("t1") != nil)
        await stop(following)
    }

    @Test func keepsWhatTheCacheHeldOfTheMachinesOfTheSettings() async throws {
        let store = Store(
            snapshot: StoreSnapshot(machines: [
                "mac": .init(sessions: [session("s1", on: "mac")]),
                "turing": .init(sessions: [session("t1", on: "turing")]),
                "wiped": .init(sessions: [session("w1", on: "wiped")]),
            ]))
        try settings.update { $0.machines = [network("turing", "Turing")] }
        machines.serve("mac", sessions: [session("s1", on: "mac")])
        let connections = MachineConnections(store: store, settings: settings)

        await connections.connectLocal(through: machines.link("mac"))

        // The service of this Mac before its data was wiped has nothing left to answer for its
        // sessions; the machine of the settings, not connected yet, keeps what it showed.
        #expect(store.session("w1") == nil)
        #expect(store.session("t1") != nil)
        #expect(store.session("s1") != nil)
        await store.disconnect(machine: "mac")
    }

    @Test func asksThisMacAgainUntilItAnswers() async {
        let link = MachineLink(client: ServiceClient(transport: FakeTransport()), stream: OfflineStreamTransport())
        let waits = Waits()
        let connections = MachineConnections(store: store, settings: settings) { _ in
            waits.count.withLock { $0 += 1 }
            await Task.yield()
        }

        let connecting = Task { await connections.connectLocal(through: link) }
        await eventually("this Mac to be asked again") { waits.count.withLock { $0 } >= 2 }
        connecting.cancel()
        await connecting.value

        #expect(connections.localMachineID == nil)
        #expect(store.connectionStates.isEmpty)
    }

    @Test func showsTheStateOfTheMachinesOfTheNetworkAlone() async throws {
        let store = Store(
            snapshot: StoreSnapshot(machines: [
                "mac": .init(sessions: [session("s1", on: "mac")]),
                "turing": .init(sessions: [session("t1", on: "turing")]),
            ]))
        try settings.update { $0.machines = [network("turing", "Turing")] }
        machines.serve("mac", sessions: [session("s1", on: "mac")])
        let connections = MachineConnections(store: store, settings: settings)
        await connections.connectLocal(through: machines.link("mac"))

        #expect(connections.remoteStatus(ofSession: "s1") == nil)
        #expect(connections.remoteStatus(ofSession: "t1") == .connecting, "not connected yet")
        #expect(connections.remoteStatus(ofSession: "unknown") == nil)
        await store.disconnect(machine: "mac")
    }

    @Test func showsNothingInTheInspectorForAMachineLive() async throws {
        machines.serve("turing", sessions: [session("t1", on: "turing")])
        try settings.update { $0.machines = [network("turing", "Turing")] }
        let connections = MachineConnections(store: store, settings: settings)
        let following = Task { await connections.follow(through: machines.networkLink) }
        await eventually("the machine to be live") { store.connectionState(of: "turing") == .live }

        #expect(connections.status(of: "turing") == .live)
        #expect(connections.remoteStatus(ofSession: "t1") == nil)
        #expect(connections.liveRemoteMachineIDs == ["turing"])
        await stop(following)
    }

    @Test func forgetsAtLaunchTheMachinesRemovedWhileTheAppWasClosed() async throws {
        let suite = "MachineConnectionsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("mac", forKey: MachineConnections.localMachineKey)
        let store = Store(
            snapshot: StoreSnapshot(machines: [
                "mac": .init(sessions: [session("s1", on: "mac")]),
                "turing": .init(sessions: [session("t1", on: "turing")]),
                "removed": .init(sessions: [session("r1", on: "removed")]),
            ]))
        try settings.update { $0.machines = [network("turing", "Turing")] }
        let connections = MachineConnections(store: store, settings: settings, defaults: defaults)

        // The service of this Mac does not answer: the list alone tells what goes.
        let following = Task {
            await connections.follow { _, _ in
                MachineLink(client: ServiceClient(transport: FakeTransport()), stream: OfflineStreamTransport())
            }
        }
        await eventually("the removed machine to be forgotten") { store.session("r1") == nil }

        #expect(store.session("s1") != nil, "this Mac, as it last answered, keeps what it showed")
        #expect(store.session("t1") != nil)
        following.cancel()
        await store.disconnect(machine: "turing")
    }

    @Test func forgetsNothingAtLaunchWithoutKnowingThisMac() async throws {
        // An app that never heard this Mac answer, as one just updated, keeps what its cache holds.
        let store = Store(snapshot: StoreSnapshot(machines: ["mac": .init(sessions: [session("s1", on: "mac")])]))
        try settings.update { $0.machines = [network("turing", "Turing")] }
        let connections = MachineConnections(store: store, settings: settings)
        let following = Task {
            await connections.follow { _, _ in
                MachineLink(client: ServiceClient(transport: FakeTransport()), stream: OfflineStreamTransport())
            }
        }
        await eventually("the list to be followed") { store.connectionStates["turing"] != nil }

        #expect(store.session("s1") != nil)
        following.cancel()
        await store.disconnect(machine: "turing")
    }

    @Test func pinsTheKeyOfThisMacAsFirstReadOnThisDevice() async throws {
        let suite = "MachineConnectionsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = P256.Signing.PrivateKey().publicKey.derRepresentation
        let other = P256.Signing.PrivateKey().publicKey.derRepresentation
        let connections = MachineConnections(store: store, settings: settings, defaults: defaults)
        #expect(connections.pinnedKeyID(of: "mac") == nil)

        await connections.connectLocal(through: machines.link("mac", signingKey: first))
        let pinned = try KeyID.of(publicKeyDER: first)
        #expect(connections.pinnedKeyID(of: "mac") == pinned)

        // A service that shows another key later does not hold the one read first.
        await connections.connectLocal(through: machines.link("mac", signingKey: other))
        #expect(connections.pinnedKeyID(of: "mac") == pinned)
        #expect(
            MachineConnections(store: Store(), settings: settings, defaults: defaults).pinnedKeyID(of: "mac") == pinned)
        await stop()
    }

    @Test func aMachineOfTheNetworkIsPinnedAtItsPairing() throws {
        try settings.update { $0.machines = [network("turing", "Turing")] }
        let connections = MachineConnections(store: store, settings: settings)
        #expect(connections.pinnedKeyID(of: "turing") == "key-turing")
        #expect(connections.pinnedKeyID(of: "unknown") == nil)
    }

    @Test func hasLoadedOnceEveryMachineIsLiveOrOutOfReach() async throws {
        #expect(!MachineConnections(store: store, settings: settings).hasLoaded, "no machine followed yet")
        machines.serve("mac")
        let connections = MachineConnections(store: store, settings: settings)
        await connections.connectLocal(through: machines.link("mac"))
        await eventually("this Mac to be live") { store.connectionState(of: "mac") == .live }
        #expect(connections.hasLoaded)

        await store.connect(
            machine: "far", client: ServiceClient(transport: FakeTransport()), transport: OfflineStreamTransport())
        await eventually("the other machine to connect") { store.connectionStates["far"] == .connecting }
        #expect(!connections.hasLoaded, "a machine connecting for the first time is waited for")
        #expect(!connections.canAskForSessions)
        await stop()
    }

    @Test func waitsForTheMachinesOfTheSettingsNotFollowedYet() async throws {
        // A session of a machine not followed yet would be taken for gone by the keepers.
        machines.serve("mac")
        try settings.update { $0.machines = [network("turing", "Turing")] }
        let connections = MachineConnections(store: store, settings: settings)
        await connections.connectLocal(through: machines.link("mac"))
        await eventually("this Mac to be live") { store.connectionState(of: "mac") == .live }

        #expect(!connections.hasLoaded)
        #expect(!connections.canAskForSessions)
        await stop()
    }
}
