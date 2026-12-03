import Foundation

/// Why the connections of the machines fail.
extension Store {
    /// Why the stream of the machine machineID last failed to open, nil once it is live or before it
    /// failed. A view of one machine reads it, which a failure of another machine leaves alone.
    public func connectionFailure(of machineID: String) -> ConnectionFailure? {
        failureEntries.observed(machineID)
    }
}
