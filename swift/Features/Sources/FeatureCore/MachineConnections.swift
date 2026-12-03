import DesignSystem
import Foundation
import Kit
import Observation

/// MachineLink is how the store reaches a machine: the client of its API and the transport of its
/// stream.
public struct MachineLink: Sendable {
    /// client sends the requests of the API.
    public let client: ServiceClient
    /// stream opens the stream of the machine.
    public let stream: any StreamTransport

    /// MachineLink reaches a machine through client and stream.
    public init(client: ServiceClient, stream: any StreamTransport) {
        self.client = client
        self.stream = stream
    }

    /// localMachine is the link of the service of this Mac, through the Unix socket of its data
    /// directory, or of the scratch service a scratch instance follows.
    public static var localMachine: MachineLink {
        MachineLink(
            client: ServiceClient(transport: UnixSocketTransport.localMachine),
            stream: UnixSocketStreamTransport.localMachine)
    }

    /// network is the link of the machine machineID, reached through its network listener as machine
    /// says (docs/remote.md), every request and stream signed with the key of the person in keys.
    public static func network(_ machine: NetworkMachine, id machineID: String, keys: any UserKey) -> MachineLink {
        MachineLink(
            client: ServiceClient(transport: NetworkTransport(machine: machine, machineID: machineID, keys: keys)),
            stream: NetworkStreamTransport(machine: machine, machineID: machineID, keys: keys))
    }
}

/// MachineConnections keeps the store connected to every machine of the user: the service of this
/// Mac through its socket, and each machine of the settings reached through the network, following
/// the list as it changes, here or on another device through iCloud. A machine taken off the list
/// is disconnected and forgotten, what the cache held of it too. With no other machine in the list,
/// the service of this Mac is the only one followed, as it always was.
///
/// The changes of the connections run one at a time, in the order they came: the store replaces
/// the connection of a machine connected again, and two connections of one machine never start at
/// once.
///
/// It pins, per device, the signing key of the service of this Mac as it first reads it, which the
/// secrets of a session are sealed against, as a machine of the network is pinned at its pairing
/// (docs/remote.md).
@MainActor @Observable
public final class MachineConnections {
    /// NetworkLink returns the link of a machine of the settings reached through the network, from
    /// its id and how it is reached.
    public typealias NetworkLink = @MainActor (String, NetworkMachine) -> MachineLink

    /// pinnedKeysKey names the key ids pinned for the services of this Mac, by machine, in the
    /// defaults.
    public static let pinnedKeysKey = "pinnedMachineKeys"
    /// localMachineKey names the id the service of this Mac last gave, in the defaults.
    public static let localMachineKey = "localMachineID"

    /// localMachineID is the identifier the service of this Mac gave, nil until it answered.
    public private(set) var localMachineID: String?

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let sleep: MachineConnection.Sleep
    @ObservationIgnored private let defaults: UserDefaults?
    /// The key id of the signing key of the service of this Mac, by machine, as first read.
    @ObservationIgnored private var pins: [String: String]
    /// The machines followed through the network, by id, as they are reached.
    @ObservationIgnored private var followed: [String: NetworkMachine] = [:]
    @ObservationIgnored private var networkLink: NetworkLink?
    /// The last change of the connections, which the next one waits for.
    @ObservationIgnored private var lastChange: Task<Void, Never>?
    /// Whether the list of the settings was followed once since the launch.
    @ObservationIgnored private var listed = false

    /// MachineConnections connects store to the machines of settings, waiting with sleep between two
    /// questions to the service of this Mac. It keeps the keys it pins in defaults, in memory alone
    /// without them.
    public init(
        store: Store, settings: SettingsModel, defaults: UserDefaults? = nil,
        sleep: @escaping MachineConnection.Sleep = SystemClock.sleep
    ) {
        self.store = store
        self.settings = settings
        self.defaults = defaults
        self.sleep = sleep
        pins = defaults?.dictionary(forKey: Self.pinnedKeysKey) as? [String: String] ?? [:]
    }

    /// connectLocal follows the service of this Mac through link, asking for its identity again
    /// every retryDelay until it answers, or until the task that runs it is cancelled. The machines
    /// the store holds that neither this Mac nor the settings name are forgotten then: the cache may
    /// hold the service of this Mac before its data was wiped, whose sessions no service answers
    /// for any more.
    public func connectLocal(through link: MachineLink = .localMachine, retryDelay: Duration = .seconds(2)) async {
        while !Task.isCancelled {
            if let machine = try? await link.client.machine() {
                pin(machine)
                await changing { await self.followLocal(machine.id, through: link) }
                return
            }
            try? await sleep(retryDelay)
        }
    }

    /// follow connects the machines of the settings reached through the network, each through the
    /// link networkLink gives, then follows the changes of the list until the task that runs it is
    /// cancelled. The app calls it once its cache is read, so a machine shows what the cache held of
    /// it before it answers.
    public func follow(through networkLink: @escaping NetworkLink) async {
        self.networkLink = networkLink
        let lists = Observations { [settings] in settings.settings.machines }
        for await entries in lists {
            await changing { await self.connect(entries) }
        }
    }

    /// isLocal tells whether machineID is the machine of this Mac.
    public func isLocal(_ machineID: String) -> Bool {
        localMachineID == machineID
    }

    /// isRemote tells whether machineID is a machine of the settings reached through the network,
    /// another than this Mac.
    public func isRemote(_ machineID: String) -> Bool {
        machineID != localMachineID && Self.networkMachines(in: settings.settings.machines)[machineID] != nil
    }

    /// canCreateSessions tells whether the app may create a session on machineID: not on a machine of
    /// the network, until the secrets of the session are sealed for it as it is created.
    public func canCreateSessions(on machineID: String) -> Bool {
        !isRemote(machineID)
    }

    /// canRelaunch tells whether a message may relaunch the imported session sessionID, which sends the
    /// settings of the user with their secrets: on a machine sessions may be created on, never on one
    /// the store does not place yet. A chat asks it as each message goes, the session it shows coming
    /// from a machine after the chat opened.
    public func canRelaunch(_ sessionID: String) -> Bool {
        store.machine(of: sessionID).map(canCreateSessions(on:)) ?? false
    }

    /// draftPlace is where a new chat beside a session of machineID, in folder, starts: there, or on
    /// this Mac, without a folder, beside a machine no session may be created on, as connections says.
    public static func draftPlace(machineID: String?, folder: String?, connections: MachineConnections?) -> (
        machineID: String?, folder: String?
    ) {
        guard let machineID, connections?.canCreateSessions(on: machineID) == false else { return (machineID, folder) }
        return (nil, nil)
    }

    /// liveRemoteMachineIDs are the machines of the network whose stream is live.
    public var liveRemoteMachineIDs: Set<String> {
        Set(remoteMachineIDs.filter { store.connectionState(of: $0) == .live })
    }

    /// remoteMachineIDs are the machines of the settings reached through the network, this Mac aside.
    private var remoteMachineIDs: [String] {
        Self.networkMachines(in: settings.settings.machines).keys.filter { $0 != localMachineID }.sorted()
    }

    /// isLocalLive tells whether the stream of the service of this Mac is live.
    public var isLocalLive: Bool {
        localMachineID.map { store.connectionState(of: $0) == .live } ?? false
    }

    /// hasLoaded tells whether the store follows a machine, and every machine it follows, and every
    /// machine of the settings reached through the network, loaded its sessions or is out of reach: a
    /// machine offline never holds back what waits for the others, and one not followed yet is
    /// waited for.
    public var hasLoaded: Bool {
        let machineIDs = Set(store.connectionStates.keys).union(remoteMachineIDs)
        return !machineIDs.isEmpty
            && machineIDs.allSatisfy { machineID in
                switch status(of: machineID) {
                case .live, .offline, .outdated, .keyRefused, .untrusted: true
                case .connecting: false
                }
            }
    }

    /// canAskForSessions tells whether a session the store does not hold may be asked for, and taken
    /// for gone when no machine has it: once every machine loaded, or is out of reach, and one is
    /// live.
    public var canAskForSessions: Bool {
        hasLoaded && store.connectionStates.values.contains(.live)
    }

    /// remoteStatus is how the app stands with the machine the session sessionID runs on, when it
    /// calls for attention: nil for a session of this Mac, of a machine the settings do not reach
    /// through the network, or of a machine live. The inspector shows nothing when all is well.
    public func remoteStatus(ofSession sessionID: String) -> ConnectionStatus? {
        guard let machineID = store.machine(of: sessionID), isRemote(machineID) else { return nil }
        let status = status(of: machineID)
        return status == .live ? nil : status
    }

    /// status is how the app stands with the machine machineID: the state of its connection and why
    /// it last failed, out of date when its service does not speak the API of the app. A machine of
    /// the settings not connected yet is connecting.
    public func status(of machineID: String) -> ConnectionStatus {
        guard let state = store.connectionStates[machineID] else { return .connecting }
        return ConnectionStatus.of(
            state, machine: store.machineInfo[machineID], failure: store.connectionFailure(of: machineID))
    }

    /// pinnedKeyID is the key id of the signing key the machine machineID must hold for the app to
    /// seal secrets for it: the one pinned at pairing for a machine of the network, the one read
    /// first for the service of this Mac, nil while none is known.
    public func pinnedKeyID(of machineID: String) -> String? {
        if isRemote(machineID) { return Self.networkMachines(in: settings.settings.machines)[machineID]?.serverKeyID }
        return pins[machineID]
    }

    /// pin pins the signing key of machine, the service of this Mac, unless a key is pinned for it
    /// already: a service that shows another key later does not hold the one first read.
    private func pin(_ machine: Hubloo_V1_Machine) {
        guard machine.hasKeys, pins[machine.id] == nil,
            let keyID = try? KeyID.of(publicKeyDER: machine.keys.signingPublicKey)
        else { return }
        pins[machine.id] = keyID
        defaults?.set(pins, forKey: Self.pinnedKeysKey)
    }

    /// networkMachines are the machines of entries reached through the network, by id, the first of
    /// an id kept.
    public static func networkMachines(in entries: [MachineEntry]) -> [String: NetworkMachine] {
        entries.reduce(into: [:]) { machines, entry in
            if case .network(let machine) = entry.transport, machines[entry.id] == nil {
                machines[entry.id] = machine
            }
        }
    }

    /// followLocal follows the service of this Mac, machineID, through link: a machine of the
    /// settings that is this Mac is reached through its socket rather than the network.
    private func followLocal(_ machineID: String, through link: MachineLink) async {
        localMachineID = machineID
        defaults?.set(machineID, forKey: Self.localMachineKey)
        followed[machineID] = nil
        let kept = Set(Self.networkMachines(in: settings.settings.machines).keys)
            .union(followed.keys)
            .union([machineID])
        await store.forgetMachines(except: kept)
        await store.connect(machine: machineID, client: link.client, transport: link.stream)
    }

    /// connect follows the machines of entries reached through the network and stops following those
    /// it no longer names, which the store forgets. A machine reached another way than before, paired
    /// again say, is connected again that way, keeping what it showed.
    private func connect(_ entries: [MachineEntry]) async {
        guard let networkLink else { return }
        var wanted = Self.networkMachines(in: entries)
        if !listed {
            listed = true
            await forgetUnlisted(keeping: Set(wanted.keys))
        }
        if let localMachineID { wanted[localMachineID] = nil }
        for machineID in followed.keys.sorted() where wanted[machineID] == nil {
            followed[machineID] = nil
            await store.disconnect(machine: machineID)
        }
        for (machineID, machine) in wanted.sorted(by: { $0.key < $1.key }) where followed[machineID] != machine {
            followed[machineID] = machine
            let link = networkLink(machineID, machine)
            await store.connect(machine: machineID, client: link.client, transport: link.stream)
        }
    }

    /// forgetUnlisted forgets, at the first list of the launch, the machines the store holds from its
    /// cache that are neither in the list, kept, nor this Mac, as it last answered: a machine removed
    /// on another device while the app was closed leaves even when the service of this Mac does not
    /// answer. Without a known id of this Mac, nothing is forgotten here.
    private func forgetUnlisted(keeping kept: Set<String>) async {
        guard let local = localMachineID ?? defaults?.string(forKey: Self.localMachineKey) else { return }
        await store.forgetMachines(except: kept.union(followed.keys).union([local]))
    }

    /// changing runs change once the changes before it ended.
    private func changing(_ change: @escaping @MainActor () async -> Void) async {
        let previous = lastChange
        let task = Task { @MainActor in
            await previous?.value
            await change()
        }
        lastChange = task
        await task.value
    }
}

extension ConnectionStatus {
    /// failuresBeforeOffline is how many attempts in a row a connection fails before its machine
    /// shows offline: a service that restarts answers again within the first ones.
    public static let failuresBeforeOffline = 3
    /// refusalsBeforeKeyRefused is how many attempts in a row a machine refuses the key before it
    /// shows so: a TLS connection reset once reads as a refusal.
    public static let refusalsBeforeKeyRefused = 2

    /// of is how the app stands with a machine, from the state of its connection, what the machine
    /// said of itself in its last Hello and why its stream last failed to open: a service that does
    /// not speak the API of the app is out of date, whatever its connection; a machine that does not
    /// prove its key says so at once, one that refuses the key once it refused it again, and one out
    /// of reach waits a few attempts.
    public static func of(
        _ state: ConnectionState, machine: Hubloo_V1_Machine?, failure: ConnectionFailure? = nil
    ) -> ConnectionStatus {
        if let machine, !MachineCompatibility.isCompatible(machine) { return .outdated }
        switch (failure, state) {
        case (.untrusted, let state) where state != .live: return .untrusted
        case (.keyRefused, .reconnecting(let attempt, _)) where attempt >= refusalsBeforeKeyRefused:
            return .keyRefused
        default: break
        }
        switch state {
        case .live: return .live
        case .connecting: return .connecting
        case .reconnecting(let attempt, _): return attempt < failuresBeforeOffline ? .connecting : .offline
        case .offline: return .offline
        }
    }
}
