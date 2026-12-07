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

    /// Returns a file holding in clear an asset of a card of a session, for a viewer that reads only
    /// files, as Quick Look or a player: the one copy of an asset in clear (`AssetStore.openableFile`),
    /// erased as the chat closes (`eraseAssetFiles(of:)`), as the app quits and starts again, and with
    /// the assets of its machine. nil for a store that keeps no assets, which has no folder for it.
    public func assetFile(_ sessionID: String, asset: Hubloo_V1_CardAsset) async throws -> URL? {
        let client = try client(for: sessionID)
        guard let assets, let machineID = machineOfSession[sessionID] else { return nil }
        return try await assets.openableFile(
            machineID: machineID, client: client, sessionID: sessionID, assetID: asset.assetID, name: asset.name,
            mediaType: asset.mediaType)
    }

    /// Erases the clear copies of the assets of a session, as its chat closes.
    public func eraseAssetFiles(of sessionID: String) {
        guard let assets, let machineID = machineOfSession[sessionID] else { return }
        Task.detached(priority: .utility) {
            await assets.eraseOpenableFiles(machineID: machineID, sessionID: sessionID)
        }
    }

    /// Erases every clear copy of an asset this launch wrote, as the app quits: at once, since the app
    /// waits for nothing then.
    public func eraseAssetFiles() {
        assets?.eraseOpenableFiles()
    }

    /// Erases the assets kept of a machine the store forgot, or whose service is another.
    func forgetAssets(of machineID: String) {
        guard let assets else { return }
        Task.detached(priority: .utility) { await assets.forget(machineID: machineID) }
    }
}
