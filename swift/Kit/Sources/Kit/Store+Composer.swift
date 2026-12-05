import CryptoKit
import Foundation
import SwiftProtobuf

/// ModelDefaults are the model and the effort a session that names none runs with, as its machine
/// tells them: concrete values, never a default whose value is unknown.
public struct ModelDefaults: Sendable, Equatable {
    /// The model, such as claude-opus-5-5.
    public let model: String
    /// The effort, such as medium; empty when the model takes none.
    public let effort: String

    public init(model: String, effort: String) {
        self.model = model
        self.effort = effort
    }

    /// The defaults a menu of the models tells, nil when it tells no model.
    init?(_ menu: Hubloo_V1_ListModelsResponse) {
        guard !menu.defaultModel.isEmpty else { return nil }
        self.init(model: menu.defaultModel, effort: menu.defaultEffort)
    }
}

/// KeptLoad is what a load keeps of a menu: for the session, for its folder, and whether the menu
/// told all it tells.
struct KeptLoad<Value> {
    var own: Value
    var shared: Value
    var complete: Bool
}

/// KeptMenu is a menu a machine gave, and when; isCurrent is false while it holds what an earlier
/// menu told and the last one did not, such as the defaults of a machine.
struct KeptMenu<Value> {
    var value: Value
    var fetchedAt: Date
    var isCurrent = true
}

/// KeptModelDefaults are defaults of a machine as one entry of the Store keeps them, with whether
/// the menu that holds them told them last.
public struct KeptModelDefaults: Sendable, Equatable {
    public let defaults: ModelDefaults
    /// Current: the last answer of the machine for this entry told these defaults, not none.
    public let isCurrent: Bool

    public init(defaults: ModelDefaults, isCurrent: Bool) {
        self.defaults = defaults
        self.isCurrent = isCurrent
    }
}

/// ComposerMenus are the menus of the composer the machines gave, kept by session and by folder: a
/// session opened for the first time shows the menus of another session in its folder until its own
/// come, or fail to.
struct ComposerMenus {
    var models: [String: KeptMenu<Hubloo_V1_ListModelsResponse>] = [:]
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
/// each session and each folder got, which the composer shows at once, those of another folder of
/// the machine standing for the commands of a new folder, and asks again at most every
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
        kept(\.models, name: "models", for: sessionID)?.value.models
    }

    /// The model and the effort a session that names none runs with, as its machine last told them
    /// for the session or its folder, else for any session of its machine; nil while none told.
    public func keptModelDefaults(for sessionID: String) -> ModelDefaults? {
        keptSessionModelDefaults(for: sessionID)?.defaults
    }

    /// The defaults of keptModelDefaults(for:), with whether the entry that holds them, the same
    /// one, told them last; those of another folder of the machine are never current.
    public func keptSessionModelDefaults(for sessionID: String) -> KeptModelDefaults? {
        if let own = kept(\.models, name: "models", for: sessionID), let defaults = ModelDefaults(own.value) {
            return KeptModelDefaults(defaults: defaults, isCurrent: own.isCurrent)
        }
        guard let machineID = machineOfSession[sessionID],
            let machine = keptMachineModelDefaults(onMachine: machineID)
        else { return nil }
        // The settings of a project can name another model for its folder: defaults borrowed from
        // another folder are never confirmed for this one.
        return KeptModelDefaults(defaults: machine.defaults, isCurrent: false)
    }

    /// The model and the effort a session that names none runs with on a machine, any machine when
    /// nil, as one of its sessions last told them; nil while none told.
    public func keptModelDefaults(onMachine machineID: String?) -> ModelDefaults? {
        keptMachineModelDefaults(onMachine: machineID)?.defaults
    }

    /// The defaults of keptModelDefaults(onMachine:), with whether the menu that holds them, the
    /// same one, told them last.
    public func keptMachineModelDefaults(onMachine machineID: String?) -> KeptModelDefaults? {
        let prefix = machineID.map { ComposerMenus.folderPrefix(machineID: $0) } ?? "folder\u{0}"
        return menus.models
            .filter { $0.key.hasPrefix(prefix) }
            .sorted { $0.value.fetchedAt > $1.value.fetchedAt }
            .lazy.compactMap { entry in
                ModelDefaults(entry.value.value).map {
                    KeptModelDefaults(defaults: $0, isCurrent: entry.value.isCurrent)
                }
            }
            .first
    }

    /// The commands last kept for a session, else for its folder until its own load fails; nil when
    /// none stand for them.
    public func keptCommands(for sessionID: String) -> [Hubloo_V1_Command]? {
        kept(\.commands, name: "commands", for: sessionID)?.value
    }

    /// The commands another folder of the machine of a session got last; nil when none did, or once
    /// the own load of the session failed. They stand for those of a session whose folder got none
    /// yet, a worktree just made for it, while its machine lists them, which takes seconds when it
    /// starts an agent to: most commands and skills are those of the user and of their plugins, the
    /// same in every folder.
    public func keptMachineCommands(for sessionID: String) -> [Hubloo_V1_Command]? {
        guard !menus.failed.contains(ComposerMenus.loadKey("commands", sessionID)),
            let machineID = machineOfSession[sessionID]
        else { return nil }
        let prefix = ComposerMenus.folderPrefix(machineID: machineID)
        return menus.commands
            .filter { $0.key.hasPrefix(prefix) }
            .max { $0.value.fetchedAt < $1.value.fetchedAt }?
            .value.value
    }

    /// Asks the machine of a session for its models, unless the session got them less than
    /// menuRefreshInterval ago or failed to less than menuRetryDelay ago, and returns those kept
    /// afterwards. A failure keeps what the session got. force asks however recent the models kept
    /// are, as once the agent switched model, which changes the effort it runs with.
    @discardableResult
    public func refreshModels(for sessionID: String, force: Bool = false) async -> [Hubloo_V1_Model]? {
        let fetch: @MainActor () async throws -> Hubloo_V1_ListModelsResponse? = { [weak self] in
            guard let self else { return nil }
            return try await client(for: sessionID).listModelMenu(sessionID)
        }
        await refresh(\.models, name: "models", for: sessionID, force: force, keep: Self.keptModels, fetch: fetch)
        return keptModels(for: sessionID)
    }

    /// The context window the agent of a session reported at the end of its last turn, in tokens;
    /// nil before it ends one.
    public func contextWindow(of sessionID: String) -> Int64? {
        contextWindows.observed(sessionID)
    }

    /// Keeps the context window an item of the agent of its session reports, when it is an end of a
    /// turn newer than any the store read: a page of older items, or the same end read again, tells
    /// no window.
    func keepContextWindow(of item: Hubloo_V1_Item) {
        guard item.agentID.isEmpty, case .turnEnded(let ended) = item.content, ended.contextWindow > 0,
            item.position > contextWindowPositions[item.sessionID] ?? -1
        else { return }
        contextWindowPositions[item.sessionID] = item.position
        if contextWindows[item.sessionID] != ended.contextWindow {
            contextWindows[item.sessionID] = ended.contextWindow
        }
    }

    /// Forgets the context window of a session whose model changed or whose agent starts again:
    /// the window told was that of the agent that ran before, which a model of another window may
    /// follow. The next end of a turn tells the window again.
    func forgetContextWindow(between previous: Hubloo_V1_Session?, and session: Hubloo_V1_Session) {
        guard let previous, contextWindows[session.id] != nil else { return }
        let restarts = session.state == .starting && previous.state != .starting
        if restarts || previous.settings.model != session.settings.model {
            contextWindows[session.id] = nil
        }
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

    /// Whether the defaults kept for a session are those its machine told last: false while the
    /// machine told none since, the last known standing in until its next answer, soon asked.
    public func keptModelDefaultsAreCurrent(for sessionID: String) -> Bool {
        keptSessionModelDefaults(for: sessionID)?.isCurrent ?? true
    }

    /// The effort the agent of a session runs with, as its machine last told it, when the session
    /// names none and its agent runs; nil otherwise.
    public func keptRunningEffort(for sessionID: String) -> String? {
        let effort = menus.models[ComposerMenus.sessionKey(sessionID)]?.value.runningEffort ?? ""
        return effort.isEmpty ? nil : effort
    }

    /// What a menu of the models keeps: the defaults known before when the machine no longer tells
    /// them, as when the menu it kept is too old for them; and, for the folder, none of what belongs
    /// to the agent of the session. A menu without defaults is asked again soon.
    static func keptModels(_ new: Hubloo_V1_ListModelsResponse, _ old: Hubloo_V1_ListModelsResponse?)
        -> KeptLoad<Hubloo_V1_ListModelsResponse>
    {
        var own = new
        if own.defaultModel.isEmpty, let old, !old.defaultModel.isEmpty {
            own.defaultModel = old.defaultModel
            own.defaultEffort = old.defaultEffort
        }
        var shared = own
        shared.runningEffort = ""
        return KeptLoad(own: own, shared: shared, complete: !new.defaultModel.isEmpty)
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
    /// menuRefreshInterval ago or failed to less than menuRetryDelay ago, which force overrides;
    /// the requests that come during a load wait for it rather than ask again, but a forced one,
    /// which asks again after it.
    private func refresh<Value>(
        _ path: WritableKeyPath<ComposerMenus, [String: KeptMenu<Value>]>, name: String, for sessionID: String,
        force: Bool = false,
        keep: @escaping @MainActor (_ new: Value, _ old: Value?) -> KeptLoad<Value> = { new, _ in
            KeptLoad(own: new, shared: new, complete: true)
        },
        fetch: @escaping @MainActor () async throws -> Value?
    ) async {
        let loadKey = ComposerMenus.loadKey(name, sessionID)
        let now = menuClock()
        if !force, let own = menus[keyPath: path][ComposerMenus.sessionKey(sessionID)],
            now.timeIntervalSince(own.fetchedAt) < Self.menuRefreshInterval
        {
            return
        }
        if !force, let retryAt = menus.retryAt[loadKey], now < retryAt { return }
        if let load = menuLoads[loadKey] {
            await load.value
            guard force, menuLoads[loadKey] == nil else { return }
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
            let sessionKey = ComposerMenus.sessionKey(sessionID)
            let kept = keep(value, menus[keyPath: path][sessionKey]?.value)
            var fetchedAt = menuClock()
            if !kept.complete {
                // A menu that lacks part of what it tells is asked again soon, not in a minute.
                fetchedAt -= Self.menuRefreshInterval
                menus.retryAt[loadKey] = menuClock().addingTimeInterval(Self.menuRetryDelay)
            }
            menus[keyPath: path][sessionKey] = KeptMenu(value: kept.own, fetchedAt: fetchedAt, isCurrent: kept.complete)
            if let folder = folderKey(of: sessionID) {
                menus[keyPath: path][folder] = KeptMenu(
                    value: kept.shared, fetchedAt: fetchedAt, isCurrent: kept.complete)
            }
        }
        menuLoads[loadKey] = load
        await load.value
    }
}
