import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// AssetStore keeps on disk the assets of the cards, each fetched once from its machine, over the
/// Unix socket or the network alike: the service copies an asset as its card is shown and never
/// changes it, so a file kept is read again rather than fetched, after a relaunch too.
///
/// An asset is the user's content, a screenshot or a document of their project: it is sealed with
/// AES-GCM under the key of the cache, bound to its machine, session and id, so a file copied onto
/// another asset does not open. A file that does not open, damaged or sealed under a key lost since,
/// is erased and fetched again. Each machine keeps its assets in a folder of its own, gone with the
/// machine, and no name holds an identifier: a machine is never served the bytes of another.
///
/// A viewer that reads only a file, Quick Look or a player, is handed the one copy in clear
/// (`openableFile`): in a folder of this launch alone, readable by the user alone, erased as the next
/// launch starts, as the app quits, as the chat that asked for it closes, and with the sealed assets.
public actor AssetStore {
    private let directory: URL
    private let keys: any CacheKeyStore
    /// The folder of the clear copies of this launch, in `open` under the folder of the assets: each
    /// launch writes in a folder of its own, so the next one erases what a crash left.
    private let launchFolder: URL
    /// The seal, made from the key on first use: the keychain may take a while.
    private var seal: CacheSeal?
    /// How many times each machine was forgotten: a fetch that was under way as its machine was
    /// forgotten keeps nothing.
    private var forgotten: [String: Int] = [:]
    /// How many times every asset was erased: a fetch that was under way as they were keeps nothing.
    private var wipes = 0
    /// How many times clear copies were erased: a copy whose fetch was under way as they were is not
    /// written.
    private var clearErasures = 0
    /// The clear copies written this launch, by the row of their asset.
    private var opened: [[String]: URL] = [:]

    /// AssetStore keeps the assets in directory, sealed with the key of keys.
    public init(directory: URL, keys: any CacheKeyStore) {
        self.directory = directory
        self.keys = keys
        launchFolder = Self.openFolder(in: directory).appending(path: UUID().uuidString, directoryHint: .isDirectory)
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
        let store = AssetStore(directory: directory(in: caches, bundleIdentifier: bundleIdentifier), keys: keys)
        store.sweepOpenableFiles()
        return store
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

    /// Returns a file holding in clear asset, of a card of the session sessionID of the machine
    /// machineID, for a viewer that reads only files, as Quick Look or a player: named after the base
    /// name of its source, with an extension of its media type, readable by the user alone, and
    /// written once a launch. It is the one copy of an asset in clear: see `eraseOpenableFiles`.
    /// Throws the error of the fetch, or `CancellationError` when clear copies were erased while it
    /// was under way.
    public func openableFile(
        of asset: Hubloo_V1_CardAsset, machineID: String, client: ServiceClient, sessionID: String
    ) async throws -> URL {
        let assetID = asset.assetID
        let row = ["asset", machineID, sessionID, assetID]
        if let file = opened[row], FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            return file
        }
        let generation = clearErasures
        let data = try await data(machineID: machineID, client: client, sessionID: sessionID, assetID: assetID)
        guard clearErasures == generation else { throw CancellationError() }
        let file = clearFolder(machineID: machineID, sessionID: sessionID)
            .appending(path: Self.name(of: CacheSeal.authenticated(row)), directoryHint: .isDirectory)
            .appending(path: Self.fileName(asset.name, mediaType: asset.mediaType), directoryHint: .notDirectory)
        try keep(data, in: file)
        opened[row] = file
        return file
    }

    /// Erases the clear copies of the assets of the session sessionID of the machine machineID, as
    /// the chat of the session closes.
    public func eraseOpenableFiles(machineID: String, sessionID: String) {
        clearErasures += 1
        opened = opened.filter { $0.key[1] != machineID || $0.key[2] != sessionID }
        try? FileManager.default.removeItem(at: clearFolder(machineID: machineID, sessionID: sessionID))
    }

    /// Erases every clear copy of this launch, as the app quits: it runs without awaiting the actor,
    /// which the app no longer waits for then.
    public nonisolated func eraseOpenableFiles() {
        try? FileManager.default.removeItem(at: launchFolder)
    }

    /// Erases the clear copies earlier launches left, as one that crashed: the app runs it as it
    /// makes the store, before any chat asks for a file.
    public nonisolated func sweepOpenableFiles() {
        try? FileManager.default.removeItem(at: Self.openFolder(in: directory))
    }

    /// Erases the assets of the machine machineID, which the app no longer follows, and their clear
    /// copies.
    public func forget(machineID: String) {
        forgotten[machineID, default: 0] += 1
        clearErasures += 1
        opened = opened.filter { $0.key[1] != machineID }
        try? FileManager.default.removeItem(at: folder(of: machineID))
        try? FileManager.default.removeItem(at: clearFolder(of: machineID))
    }

    /// Erases the assets of every machine, as the cache of the app is emptied, and their clear
    /// copies: each is fetched again the next time a card shows it.
    public func wipe() {
        wipes += 1
        clearErasures += 1
        opened = [:]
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

    /// The folder of the clear copies of every launch under directory.
    private static func openFolder(in directory: URL) -> URL {
        directory.appending(path: "open", directoryHint: .isDirectory)
    }

    /// The folder of the clear copies of a machine this launch.
    private func clearFolder(of machineID: String) -> URL {
        launchFolder.appending(path: Self.name(of: Data(machineID.utf8)), directoryHint: .isDirectory)
    }

    /// The folder of the clear copies of a session this launch, in the folder of its machine.
    private func clearFolder(machineID: String, sessionID: String) -> URL {
        clearFolder(of: machineID).appending(
            path: Self.name(of: CacheSeal.authenticated(["session", machineID, sessionID])),
            directoryHint: .isDirectory)
    }

    /// The name of the clear copy of an asset: the base name of its source, which the viewer shows,
    /// without a separator or a leading dot, ending with an extension of its media type, so the
    /// copy of an image never opens as a script whatever its source was named.
    static func fileName(_ name: String, mediaType: String) -> String {
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars { scalars.append(unsafe.contains(scalar) ? "_" : scalar) }
        var base = String(scalars).trimmingCharacters(in: .whitespaces)
        while base.hasPrefix(".") { base.removeFirst() }
        base = String(base.prefix(Self.longestName))
        if base.isEmpty { base = "asset" }
        let type = UTType(mimeType: mediaType)
        let named = UTType(filenameExtension: (base as NSString).pathExtension)
        if let type, let named, named.conforms(to: type) { return base }
        return "\(base).\(type?.preferredFilenameExtension ?? "bin")"
    }

    /// The longest base name a clear copy keeps, in characters.
    static let longestName = 120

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
