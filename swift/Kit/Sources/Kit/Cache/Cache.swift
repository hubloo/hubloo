import Foundation

/// A Cache keeps on the device what the Store last showed, so the app opens on it before the
/// services answer. It is never a source of truth: it can be wiped at any time, and what the
/// services say replaces what it holds.
///
/// A cache holds, per machine, the identity the service gave itself, the cursor of the last event
/// applied, the session summaries, the states of their modules, the git state of each session, the
/// projects of the machine, and the latest page of items of the sessions opened most recently, a
/// bounded number of them across every machine: the page of one list of the session, its scope
/// said. It never holds the settings of a session: they
/// carry keys and tokens.
///
/// A batch either replaces all a cache holds of a machine, or amends it. An amendment of a machine
/// the cache does not hold is dropped, and so is a page of items of a session it does not hold, and
/// an amendment of a page it does not hold: the cache only ever holds a machine, and a page, as a
/// whole, so its cursor never runs ahead of what it holds. Sessions are told apart by machine: the
/// same id under two machines names two sessions.
public protocol Cache: Sendable {
    /// Returns what the cache holds; an empty snapshot when it holds nothing or cannot be read.
    func load() async -> StoreSnapshot
    /// Applies batch as a whole: the forgotten machines first, then the changes of each machine.
    func write(_ batch: CacheBatch) async throws
    /// Forgets everything.
    func wipe() async throws
}

/// CacheBatch is what changed in the Store since the last write to its cache.
public struct CacheBatch: Sendable, Equatable {
    /// ItemPage is the latest page of a list of items of a session, whole or amended.
    public struct ItemPage: Sendable, Equatable {
        /// Whether items are the whole page, replacing the page held, rather than the items added or
        /// changed in it.
        public var replaces: Bool
        /// The items, in any order.
        public var items: [Hubloo_V1_Item]
        /// The position of the oldest item of the page: the items held before it leave the cache.
        public var oldestPosition: Int64?
        /// Whether older items remain on the service.
        public var hasOlder: Bool
        /// When the user last opened the session: the pages of the sessions opened least recently
        /// leave the cache first.
        public var openedAt: Date
        /// The scope of the items of the page. An amendment of a page held of another scope is
        /// dropped.
        public var scope: ItemScope

        public init(
            replaces: Bool = true, items: [Hubloo_V1_Item] = [], oldestPosition: Int64? = nil, hasOlder: Bool = false,
            openedAt: Date = .distantPast, scope: ItemScope = .all
        ) {
            self.scope = scope
            self.replaces = replaces
            self.items = items
            self.oldestPosition = oldestPosition
            self.hasOlder = hasOlder
            self.openedAt = openedAt
        }
    }

    /// MachineChanges is what changed of one machine.
    public struct MachineChanges: Sendable, Equatable {
        /// Whether these changes replace all the cache holds of the machine rather than amend it.
        public var replaces: Bool
        /// The identity the service gave itself in Hello, when it changed.
        public var identity: String?
        /// The sequence of the last event applied, when it changed.
        public var cursor: Int64?
        /// The sessions added or changed.
        public var sessions: [Hubloo_V1_Session]
        /// The sessions gone, with their items.
        public var removedSessions: Set<String>
        /// The sessions whose page of items leaves the cache, before the pages are written.
        public var droppedPages: Set<String>
        /// The latest page of items per session id.
        public var itemPages: [String: ItemPage]
        /// The states of the modules per session id, replacing those held.
        public var modules: [String: [Hubloo_V1_ModuleState]]
        /// The git state per session id, replacing the one held.
        public var gitStates: [String: Hubloo_V1_GitState]
        /// The projects added or changed.
        public var projects: [Hubloo_V1_Project]

        public init(
            replaces: Bool = false, identity: String? = nil, cursor: Int64? = nil, sessions: [Hubloo_V1_Session] = [],
            removedSessions: Set<String> = [], droppedPages: Set<String> = [], itemPages: [String: ItemPage] = [:],
            modules: [String: [Hubloo_V1_ModuleState]] = [:], gitStates: [String: Hubloo_V1_GitState] = [:],
            projects: [Hubloo_V1_Project] = []
        ) {
            self.replaces = replaces
            self.identity = identity
            self.cursor = cursor
            self.sessions = sessions
            self.removedSessions = removedSessions
            self.droppedPages = droppedPages
            self.itemPages = itemPages
            self.modules = modules
            self.gitStates = gitStates
            self.projects = projects
        }
    }

    /// The machines to forget, with all the cache holds of them.
    public var forgottenMachines: Set<String>
    /// The changes per machine id.
    public var machines: [String: MachineChanges]

    public init(forgottenMachines: Set<String> = [], machines: [String: MachineChanges] = [:]) {
        self.forgottenMachines = forgottenMachines
        self.machines = machines
    }

    /// Whether the batch changes nothing.
    public var isEmpty: Bool { forgottenMachines.isEmpty && machines.isEmpty }
}

extension ItemScope {
    /// The scope as a cache keeps it: empty for every agent, "main", or "agent:" then the agent id.
    var cacheKey: String {
        switch self {
        case .all: ""
        case .main: "main"
        case .agent(let agentID): "agent:" + agentID
        }
    }

    /// The scope a cache kept as key; every agent for a key it does not know.
    init(cacheKey key: String) {
        if key == "main" {
            self = .main
        } else if key.hasPrefix("agent:") {
            self = .agent(String(key.dropFirst("agent:".count)))
        } else {
            self = .all
        }
    }
}

extension Hubloo_V1_Session {
    /// The session without what a cache must never hold: its settings carry keys and tokens.
    var cacheable: Hubloo_V1_Session {
        var session = self
        session.clearSettings()
        return session
    }
}
