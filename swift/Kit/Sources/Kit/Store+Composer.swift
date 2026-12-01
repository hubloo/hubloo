import CryptoKit
import Foundation
import SwiftProtobuf

/// KeptMenu is a menu a machine gave, and when.
struct KeptMenu<Value> {
    var value: Value
    var fetchedAt: Date
}

/// ComposerMenus are the menus of the composer the machines gave, kept by session and by folder: a
/// session opened for the first time shows the menus of another session in its folder until its own
/// come, or fail to.
struct ComposerMenus {
    var models: [String: KeptMenu<[Hubloo_V1_Model]>] = [:]
    var commands: [String: KeptMenu<[Hubloo_V1_Command]>] = [:]
    /// The menus of a session whose last load failed, by the key of the load: the menu of its folder
    /// no longer stands for its own.
    var failed: Set<String> = []
    /// When a menu of a session whose load failed may be asked again, by the key of the load.
    var retryAt: [String: Date] = [:]

    static func sessionKey(_ sessionID: String) -> String { "session\u{0}" + sessionID }

    /// The key of the menus of a folder of a machine, which only the sessions of the same worktree
    /// and the same settings share.
    static func folderKey(machineID: String, cwd: String, worktree: String, settings: String) -> String {
        folderPrefix(machineID: machineID) + cwd + "\u{0}" + worktree + "\u{0}" + settings
    }

    static func folderPrefix(machineID: String) -> String { "folder\u{0}" + machineID + "\u{0}" }

    static func loadKey(_ name: String, _ sessionID: String) -> String { name + "\u{0}" + sessionID }

    /// Forgets the menus of a session gone.
    mutating func forget(sessionID: String) {
        let key = Self.sessionKey(sessionID)
        models[key] = nil
        commands[key] = nil
        for name in ["models", "commands"] {
            failed.remove(Self.loadKey(name, sessionID))
            retryAt[Self.loadKey(name, sessionID)] = nil
        }
    }

    /// Forgets the menus of the folders of a machine forgotten.
    mutating func forget(machineID: String) {
        let prefix = Self.folderPrefix(machineID: machineID)
        models = models.filter { !$0.key.hasPrefix(prefix) }
        commands = commands.filter { !$0.key.hasPrefix(prefix) }
    }
}

/// The menus of the composer, asked of the machine of each session. The Store keeps the last ones
/// each session and each folder got, which the composer shows at once, and asks again at most every
/// menuRefreshInterval: switching between sessions asks nothing. A load that fails is not tried
/// again before menuRetryDelay, however often the user types.
extension Store {
    /// How long the menus a session got are shown without asking its machine again.
    public static let menuRefreshInterval: TimeInterval = 60
    /// How long a menu whose load failed waits before it is asked again.
    public static let menuRetryDelay: TimeInterval = 5

    /// The models the agent of a session can switch to, in the order of the menu.
    public func models(for sessionID: String) async throws -> [Hubloo_V1_Model] {
        try await client(for: sessionID).listModels(sessionID)
    }

    /// The slash commands and the skills the agent of a session offers.
    public func commands(for sessionID: String) async throws -> [Hubloo_V1_Command] {
        try await client(for: sessionID).listCommands(sessionID)
    }

    /// The models last kept for a session, else for its folder until its own load fails; nil when
    /// none stand for them.
    public func keptModels(for sessionID: String) -> [Hubloo_V1_Model]? {
        kept(\.models, name: "models", for: sessionID)?.value
    }

    /// The commands last kept for a session, else for its folder until its own load fails; nil when
    /// none stand for them.
    public func keptCommands(for sessionID: String) -> [Hubloo_V1_Command]? {
        kept(\.commands, name: "commands", for: sessionID)?.value
    }

    /// Asks the machine of a session for its models, unless the session got them less than
    /// menuRefreshInterval ago or failed to less than menuRetryDelay ago, and returns those kept
    /// afterwards. A failure keeps what the session got.
    @discardableResult
    public func refreshModels(for sessionID: String) async -> [Hubloo_V1_Model]? {
        await refresh(\.models, name: "models", for: sessionID) { [weak self] in
            try await self?.models(for: sessionID)
        }
        return keptModels(for: sessionID)
    }

    /// Asks the machine of a session for its commands, unless the session got them less than
    /// menuRefreshInterval ago or failed to less than menuRetryDelay ago, and returns those kept
    /// afterwards. A failure keeps what the session got.
    @discardableResult
    public func refreshCommands(for sessionID: String) async -> [Hubloo_V1_Command]? {
        await refresh(\.commands, name: "commands", for: sessionID) { [weak self] in
            try await self?.commands(for: sessionID)
        }
        return keptCommands(for: sessionID)
    }

    /// The files and folders of the folder of a session that match query, the best first, limit of
    /// them at most.
    public func suggestFiles(for sessionID: String, query: String, limit: Int32) async throws
        -> [Hubloo_V1_FileSuggestion]
    {
        try await client(for: sessionID).suggestFiles(sessionID, query: query, limit: limit)
    }

    /// The key of the folder of a session, nil when the session is unknown: its folder, its worktree
    /// and a digest of what of its settings changes the menus, its environment and the settings of
    /// Claude Code.
    private func folderKey(of sessionID: String) -> String? {
        guard let session = sessionsByID[sessionID], let machineID = machineOfSession[sessionID] else { return nil }
        var shaping = Hubloo_V1_SessionSettings()
        shaping.env = session.settings.env
        shaping.claudeSettingsJson = session.settings.claudeSettingsJson
        var options = BinaryEncodingOptions()
        options.useDeterministicOrdering = true
        let data = (try? shaping.serializedData(options: options)) ?? Data()
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let worktree = gitBySession[sessionID]?.worktree ?? ""
        return ComposerMenus.folderKey(machineID: machineID, cwd: session.cwd, worktree: worktree, settings: digest)
    }

    private func kept<Value>(
        _ path: KeyPath<ComposerMenus, [String: KeptMenu<Value>]>, name: String, for sessionID: String
    ) -> KeptMenu<Value>? {
        if let own = menus[keyPath: path][ComposerMenus.sessionKey(sessionID)] { return own }
        guard !menus.failed.contains(ComposerMenus.loadKey(name, sessionID)) else { return nil }
        return folderKey(of: sessionID).flatMap { menus[keyPath: path][$0] }
    }

    /// Loads a menu of a session through fetch, unless the session got it less than
    /// menuRefreshInterval ago or failed to less than menuRetryDelay ago; the requests that come
    /// during a load wait for it rather than ask again.
    private func refresh<Value>(
        _ path: WritableKeyPath<ComposerMenus, [String: KeptMenu<Value>]>, name: String, for sessionID: String,
        fetch: @escaping @MainActor () async throws -> Value?
    ) async {
        let loadKey = ComposerMenus.loadKey(name, sessionID)
        let now = menuClock()
        if let own = menus[keyPath: path][ComposerMenus.sessionKey(sessionID)],
            now.timeIntervalSince(own.fetchedAt) < Self.menuRefreshInterval
        {
            return
        }
        if let retryAt = menus.retryAt[loadKey], now < retryAt { return }
        if let load = menuLoads[loadKey] {
            await load.value
            return
        }
        let load = Task { [weak self] in
            let value = try? await fetch()
            guard let self else { return }
            menuLoads[loadKey] = nil
            guard let value else {
                menus.failed.insert(loadKey)
                menus.retryAt[loadKey] = menuClock().addingTimeInterval(Self.menuRetryDelay)
                return
            }
            menus.failed.remove(loadKey)
            menus.retryAt[loadKey] = nil
            let kept = KeptMenu(value: value, fetchedAt: menuClock())
            menus[keyPath: path][ComposerMenus.sessionKey(sessionID)] = kept
            if let folder = folderKey(of: sessionID) { menus[keyPath: path][folder] = kept }
        }
        menuLoads[loadKey] = load
        await load.value
    }
}
