import CryptoKit
import Foundation

/// AssetStore keeps on disk the assets of the cards, each fetched once from its machine, over the
/// Unix socket or the network alike: the service copies an asset as its card is shown and never
/// changes it, so a file kept is read again rather than fetched, after a relaunch too.
///
/// An asset is the user's content, a screenshot or a document of their project: it is sealed with
/// AES-GCM under the key of the cache, bound to its machine, session and id, so a file copied onto
/// another asset does not open. A file that does not open, damaged or sealed under a key lost since,
/// is erased and fetched again. Each machine keeps its assets in a folder of its own, gone with the
/// machine, and no name holds an identifier: a machine is never served the bytes of another.
public actor AssetStore {
    private let directory: URL
    private let keys: any CacheKeyStore
    /// The seal, made from the key on first use: the keychain may take a while.
    private var seal: CacheSeal?
    /// How many times each machine was forgotten: a fetch that was under way as its machine was
    /// forgotten keeps nothing.
    private var forgotten: [String: Int] = [:]
    /// How many times every asset was erased: a fetch that was under way as they were keeps nothing.
    private var wipes = 0

    /// AssetStore keeps the assets in directory, sealed with the key of keys.
    public init(directory: URL, keys: any CacheKeyStore) {
        self.directory = directory
        self.keys = keys
    }

    /// AssetStore keeps the assets in a folder of the caches of the app, `card-assets`, sealed with
    /// the key of the cache of the app: outside a sandbox the Caches directory is shared by every app.
    public static func inCachesDirectory(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        keys: any CacheKeyStore = KeychainCacheKeyStore(
            accessGroup: KeychainAccessGroup.shared(in: Bundle.main.infoDictionary))
    ) throws -> AssetStore {
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return AssetStore(directory: directory(in: caches, bundleIdentifier: bundleIdentifier), keys: keys)
    }

    /// The folder of the assets under caches, in the folder of the app.
    static func directory(in caches: URL, bundleIdentifier: String?) -> URL {
        caches.appending(path: bundleIdentifier ?? "com.hubloo.app", directoryHint: .isDirectory)
            .appending(path: "card-assets", directoryHint: .isDirectory)
    }

    /// Returns the bytes of the asset assetID of a card of the session sessionID of the machine
    /// machineID, read from the disk once kept, fetched through client otherwise; throws the error of
    /// the fetch, which keeps nothing.
    public func data(machineID: String, client: ServiceClient, sessionID: String, assetID: String) async throws
        -> Data
    {
        let row = ["asset", machineID, sessionID, assetID]
        // Without the key, out of a keychain that fails, the asset is fetched and kept nowhere.
        guard let seal = try? sealing() else { return try await client.asset(sessionID, assetID: assetID).data }
        let file = file(of: row)
        if let kept = try? Data(contentsOf: file, options: .mappedIfSafe) {
            if let data = try? seal.open(kept, row) { return data }
            try? FileManager.default.removeItem(at: file)
        }
        let generation = (forgotten[machineID, default: 0], wipes)
        let data = try await client.asset(sessionID, assetID: assetID).data
        // A file that cannot be kept, on a full disk say, costs another fetch, never the asset.
        if (forgotten[machineID, default: 0], wipes) == generation {
            try? keep(seal.seal(data, row), in: file)
        }
        return data
    }

    /// Erases the assets of the machine machineID, which the app no longer follows.
    public func forget(machineID: String) {
        forgotten[machineID, default: 0] += 1
        try? FileManager.default.removeItem(at: folder(of: machineID))
    }

    /// Erases the assets of every machine, as the cache of the app is emptied: each is fetched
    /// again the next time a card shows it.
    public func wipe() {
        wipes += 1
        try? FileManager.default.removeItem(at: directory)
    }

    private func sealing() throws -> CacheSeal {
        if let seal { return seal }
        let made = CacheSeal(key: try keys.key())
        seal = made
        return made
    }

    /// The folder of the assets of a machine.
    private func folder(of machineID: String) -> URL {
        directory.appending(path: Self.name(of: Data(machineID.utf8)), directoryHint: .isDirectory)
    }

    /// The file of the asset a row names, in the folder of its machine.
    private func file(of row: [String]) -> URL {
        folder(of: row[1]).appending(path: Self.name(of: CacheSeal.authenticated(row)), directoryHint: .notDirectory)
    }

    /// Writes sealed into file, readable by the user alone from the moment it exists, then moved into
    /// place in one step: a reader finds the whole file or none.
    private func keep(_ sealed: Data, in file: URL) throws {
        let folder = file.deletingLastPathComponent()
        let owner: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: owner)
        let draft = folder.appending(path: ".\(UUID().uuidString)", directoryHint: .notDirectory)
        guard
            FileManager.default.createFile(
                atPath: draft.path(percentEncoded: false), contents: sealed, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        guard rename(draft.path(percentEncoded: false), file.path(percentEncoded: false)) == 0 else {
            try? FileManager.default.removeItem(at: draft)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// A name of the folder for some bytes: their SHA-256, in hexadecimal, which tells nothing of them.
    private static func name(of bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
