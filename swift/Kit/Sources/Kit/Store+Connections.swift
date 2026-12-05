import Foundation

/// How the connections of the machines stand, and why they fail.
extension Store {
    /// The state of the connection of the machine machineID.
    public func connectionState(of machineID: String) -> ConnectionState {
        connectionEntries.observed(machineID) ?? .offline
    }

    /// Why the stream of the machine machineID last failed to open, nil once it is live or before it
    /// failed. A view of one machine reads it, which a failure of another machine leaves alone.
    public func connectionFailure(of machineID: String) -> ConnectionFailure? {
        failureEntries.observed(machineID)
    }
}
