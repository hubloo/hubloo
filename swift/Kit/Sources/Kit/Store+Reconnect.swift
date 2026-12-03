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
}
