import Foundation

/// AssetStore keeps on disk the assets of the cards of one machine, each fetched once through its
/// client, over the Unix socket or the network alike: the service copies an asset as its card is
/// shown and never changes it, so a file kept is read again rather than fetched, after a relaunch
/// too.
public actor AssetStore {
    private let client: ServiceClient
    private let directory: URL

    /// AssetStore fetches the assets through client and keeps them in directory, created as the first
    /// one is kept.
    public init(client: ServiceClient, directory: URL) {
        self.client = client
        self.directory = directory
    }

    /// AssetStore keeps the assets in a folder of the caches of the app, `card-assets`: outside a
    /// sandbox the Caches directory is shared by every app.
    public static func inCachesDirectory(
        client: ServiceClient, bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) throws -> AssetStore {
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return AssetStore(client: client, directory: directory(in: caches, bundleIdentifier: bundleIdentifier))
    }

    /// The folder of the assets under caches, in the folder of the app.
    static func directory(in caches: URL, bundleIdentifier: String?) -> URL {
        caches.appending(path: bundleIdentifier ?? "com.hubloo.app", directoryHint: .isDirectory)
            .appending(path: "card-assets", directoryHint: .isDirectory)
    }

    /// Returns the bytes of the asset assetID of a card of the session sessionID, read from the disk
    /// once kept; throws the error of the fetch, which keeps nothing.
    public func data(sessionID: String, assetID: String) async throws -> Data {
        let file = file(of: assetID)
        if let kept = try? Data(contentsOf: file, options: .mappedIfSafe) { return kept }
        let data = try await client.asset(sessionID, assetID: assetID).data
        // A file that cannot be kept, on a full disk say, costs another fetch, never the asset.
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        return data
    }

    /// The file of an asset: its id escaped into a name of the folder, whatever the service sent, so
    /// no id reaches a path out of it.
    private func file(of assetID: String) -> URL {
        let name = assetID.addingPercentEncoding(withAllowedCharacters: Self.nameCharacters) ?? ""
        return directory.appending(path: name, directoryHint: .notDirectory)
    }

    /// The characters a name keeps as they are, those of the ids the service makes.
    private static let nameCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
}
