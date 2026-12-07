import Foundation

/// PreparedSnapshot is the snapshot of the settings of a session as one machine takes it, which
/// Store.prepare alone makes (docs/remote.md, Sealed secrets): its secrets sealed for the service of
/// that machine, or in clear to a service without keys reached through a socket of this Mac. The
/// commands that send settings take it, so none sends a snapshot that skipped the checks, nor sends
/// to a machine the snapshot of another.
public struct PreparedSnapshot: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// machineID is the machine the snapshot was prepared for.
    public let machineID: String
    let snapshot: SessionSnapshot

    init(machineID: String, snapshot: SessionSnapshot) {
        self.machineID = machineID
        self.snapshot = snapshot
    }

    /// message is what the transport sends.
    var message: Hubloo_V1_SessionSettings { snapshot.message }
    /// isSealed tells whether the secrets went sealed for the service.
    public var isSealed: Bool { snapshot.isSealed }
    public var model: String { snapshot.model }
    public var effort: String { snapshot.effort }
    public var permissionMode: String { snapshot.permissionMode }

    public var description: String { "PreparedSnapshot(machineID: \(machineID), \(snapshot.description))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(self, children: ["machineID": machineID, "snapshot": snapshot], displayStyle: .struct)
    }
}

/// The secrets of the settings a session takes, on their way to its machine (docs/remote.md, Sealed
/// secrets): every snapshot the app sends, as a session is created or a message relaunches an
/// imported one, goes through prepare first, the commands taking nothing else.
extension Store {
    /// reachesLocally tells whether the requests to the machine machineID go through a socket of
    /// this device (LocalTransport): the one way the secrets of a session may go in clear, to a
    /// service too old to seal them. It reads the transport the store follows the machine through,
    /// never what the settings say of it.
    public func reachesLocally(_ machineID: String) -> Bool {
        machines[machineID]?.client.transport is any LocalTransport
    }

    /// prepare returns snapshot as it goes to the machine machineID
    /// (SessionSnapshot.prepared(for:pinnedKeyID:overSocket:)): sealed for its service when it gives
    /// its keys and its signing key has the key id pinnedKeyID, the one pinned at pairing or, for the
    /// service of this Mac, the one first read; in clear only to a service without keys reached
    /// through a socket of this Mac. Its keys are those of its Hello, or, before it said Hello, those
    /// it answers. Keys that fail the checks, or a service that answers as another machine, throw
    /// RemoteMachineError, and nothing goes.
    public func prepare(_ snapshot: SessionSnapshot, for machineID: String, pinnedKeyID: String?) async throws
        -> PreparedSnapshot
    {
        let (_, machine) = try await sealingTarget(machineID)
        let prepared = try snapshot.prepared(
            for: machine, pinnedKeyID: pinnedKeyID, overSocket: reachesLocally(machineID))
        return PreparedSnapshot(machineID: machineID, snapshot: prepared)
    }

    /// sealingTarget returns the client of the machine machineID and the machine as it tells its keys,
    /// for a secret sealed for its service: the keys of its Hello, or, before it said Hello, those it
    /// answers. A service that answers as another machine throws RemoteMachineError.serverKeyMismatch.
    func sealingTarget(_ machineID: String) async throws -> (client: ServiceClient, machine: Hubloo_V1_Machine) {
        guard let client = machines[machineID]?.client else { throw StoreError.unknownMachine(machineID) }
        let machine: Hubloo_V1_Machine
        if let info = machineInfo[machineID] {
            machine = info
        } else {
            machine = try await client.machine()
        }
        guard machine.id.isEmpty || machine.id == machineID else { throw RemoteMachineError.serverKeyMismatch }
        return (client, machine)
    }
}
