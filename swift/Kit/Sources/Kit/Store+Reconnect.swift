import Foundation

/// The connections of the machines tried again right away, rather than once their delay ends.
extension Store {
    /// Reconnects every machine right away: the app calls it when the network comes back, on wake
    /// and in the foreground.
    public func reconnectNow() async {
        for machine in machines.values {
            await machine.connection.reconnectNow()
        }
    }

    /// Reconnects the machine machineID right away: the user asks for it where its connection is
    /// lost.
    public func reconnectNow(machine machineID: String) async {
        await machines[machineID]?.connection.reconnectNow()
    }
}
