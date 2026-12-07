import Foundation

/// The assets of the cards the agents show, read from the machine of their session and kept on the
/// disk of the app, as long as the store follows the machine.
extension Store {
    /// Returns the bytes of the asset assetID of a card of a session, from its machine the first
    /// time, from the disk of the app after.
    public func asset(_ sessionID: String, assetID: String) async throws -> Data {
        let client = try client(for: sessionID)
        guard let assets, let machineID = machineOfSession[sessionID] else {
            return try await client.asset(sessionID, assetID: assetID).data
        }
        return try await assets.data(machineID: machineID, client: client, sessionID: sessionID, assetID: assetID)
    }

    /// Erases the assets kept of a machine the store forgot, or whose service is another.
    func forgetAssets(of machineID: String) {
        guard let assets else { return }
        Task.detached(priority: .utility) { await assets.forget(machineID: machineID) }
    }
}
