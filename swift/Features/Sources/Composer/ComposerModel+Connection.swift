import Foundation
import Kit

/// The line of a lost connection: while the stream of the machine of the session is lost, the
/// composer says so, and in how long the machine is tried again.
extension ComposerModel {
    /// What the line of a lost connection says of the machine of the session; nil while its stream
    /// is live, or lost for a moment only.
    public var connection: ConnectionReading? {
        guard let machineID = store.machine(of: sessionID) else { return nil }
        return ConnectionReading(store.connectionState(of: machineID), machineName: machineName(of: machineID))
    }

    /// Tries the connection of the machine of the session again now, rather than once its delay
    /// ends.
    public func retryConnection() async {
        guard let machineID = store.machine(of: sessionID) else { return }
        await commands.reconnectNow(machine: machineID)
    }

    /// The name of the machine machineID, as the settings list it: the one it gave itself, else the
    /// one the settings hold, all a machine not reached since the app started has.
    func machineName(of machineID: String) -> String {
        if let name = store.machineInfo[machineID]?.name, !name.isEmpty { return name }
        return settings?.settings.machines.first { $0.id == machineID }?.name ?? machineID
    }
}
