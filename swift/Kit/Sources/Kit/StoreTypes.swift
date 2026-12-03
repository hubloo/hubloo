import Foundation
import Observation

/// PendingMessage is a message the user sent that no item of the service reflects yet: the one
/// thing the app shows before the service confirms it.
public struct PendingMessage: Sendable, Equatable, Identifiable {
    /// The identifier the app gave the message, which the item of the service carries back.
    public let clientMessageID: String
    public let sessionID: String
    public let text: String
    /// The images it carries, whose previews show until the item of the service shows its own.
    public let images: [MessageImage]

    public init(clientMessageID: String, sessionID: String, text: String, images: [MessageImage] = []) {
        self.clientMessageID = clientMessageID
        self.sessionID = sessionID
        self.text = text
        self.images = images
    }

    public var id: String { clientMessageID }
}

/// LiveState is the passing state of a session: what the agent does right now, and the text it is
/// writing, not yet in the durable items.
public struct LiveState: Sendable, Equatable {
    /// What the agent does, when the service said.
    public var activity: Hubloo_V1_Activity?
    /// The text streamed per item id, to show after the text of the item.
    public var text: [String: String] = [:]

    public init(activity: Hubloo_V1_Activity? = nil, text: [String: String] = [:]) {
        self.activity = activity
        self.text = text
    }
}

/// StoreSnapshot is what a Store starts from: the content of a cache, so the app never opens empty.
public struct StoreSnapshot: Sendable {
    /// MachineSnapshot is what is known of one machine.
    public struct MachineSnapshot: Sendable {
        public var sessions: [Hubloo_V1_Session]
        /// The loaded items per session id, in any order.
        public var items: [String: [Hubloo_V1_Item]]
        /// The scope of the items of each session, `.all` when missing.
        public var itemScopes: [String: ItemScope]
        /// The session ids whose older items remain on the service, in the scope of their items.
        public var sessionsWithOlderItems: Set<String>
        /// The states of the modules per session id.
        public var modules: [String: [Hubloo_V1_ModuleState]]
        /// The git state per session id.
        public var gitStates: [String: Hubloo_V1_GitState]
        /// The projects the machine found.
        public var projects: [Hubloo_V1_Project]
        /// When the user last opened each session whose items are loaded, by session id.
        public var openedAt: [String: Date]
        /// The sequence of the last event applied: the stream resumes after it.
        public var cursor: Int64
        /// The identity the service gave itself in Hello; the cursor is only valid with it.
        public var identity: String

        public init(
            sessions: [Hubloo_V1_Session] = [], items: [String: [Hubloo_V1_Item]] = [:],
            sessionsWithOlderItems: Set<String> = [], modules: [String: [Hubloo_V1_ModuleState]] = [:],
            cursor: Int64 = 0, identity: String = "", openedAt: [String: Date] = [:],
            gitStates: [String: Hubloo_V1_GitState] = [:], projects: [Hubloo_V1_Project] = [],
            itemScopes: [String: ItemScope] = [:]
        ) {
            self.itemScopes = itemScopes
            self.gitStates = gitStates
            self.projects = projects
            self.sessions = sessions
            self.items = items
            self.sessionsWithOlderItems = sessionsWithOlderItems
            self.modules = modules
            self.cursor = cursor
            self.identity = identity
            self.openedAt = openedAt
        }
    }

    /// The machines by id.
    public var machines: [String: MachineSnapshot]

    public init(machines: [String: MachineSnapshot] = [:]) {
        self.machines = machines
    }
}

/// What the Store cannot do.
public enum StoreError: Error, Equatable {
    case unknownMachine(String)
    case unknownSession(String)
    /// preparedForAnotherMachine says settings prepared for one machine were about to go to the
    /// machine of the given id.
    case preparedForAnotherMachine(String)
}

extension Store {
    /// Shows what snapshot holds, but the archived sessions whose items it does not hold: the store
    /// reads those on demand, and they leave the cache, which a store paging every session had
    /// filled with thousands of archived imports.
    func hold(_ snapshot: StoreSnapshot) {
        for (machineID, machine) in snapshot.machines {
            cursors[machineID] = machine.cursor
            if !machine.identity.isEmpty { identities[machineID] = machine.identity }
            var leftOut: Set<String> = []
            for session in machine.sessions {
                guard !session.archived || machine.items[session.id] != nil else {
                    leftOut.insert(session.id)
                    continue
                }
                sessionsByID[session.id] = session
                machineOfSession[session.id] = machineID
            }
            if !leftOut.isEmpty { markCache(machineID) { $0.removedSessions.formUnion(leftOut) } }
            for (sessionID, items) in machine.items where sessionsByID[sessionID] != nil {
                let list = ItemList(sessionID: sessionID, scope: machine.itemScopes[sessionID] ?? .all)
                itemLists[list] = items.sorted { $0.position < $1.position }
                items.forEach(keepContextWindow(of:))
                if machine.sessionsWithOlderItems.contains(sessionID) { listsWithOlderItems.insert(list) }
            }
            openedAt.merge(machine.openedAt) { $1 }
            for (sessionID, modules) in machine.modules where sessionsByID[sessionID] != nil {
                modulesBySession[sessionID] = Dictionary(
                    modules.map { ($0.moduleID, $0) }, uniquingKeysWith: { $0.version >= $1.version ? $0 : $1 })
            }
            for (sessionID, git) in machine.gitStates where sessionsByID[sessionID] != nil {
                gitBySession[sessionID] = git
            }
            if !machine.projects.isEmpty {
                projectsByMachine[machineID] = Dictionary(machine.projects.map { ($0.id, $0) }) { $1 }
            }
        }
        rebuildSessionIndex()
    }

    /// What the store holds, for a cache to save.
    public func snapshot() -> StoreSnapshot {
        var snapshot = StoreSnapshot()
        for (machineID, cursor) in cursors {
            snapshot.machines[machineID] = StoreSnapshot.MachineSnapshot(
                cursor: cursor, identity: identities[machineID] ?? "")
        }
        for (sessionID, session) in sessionsByID {
            guard let machineID = machineOfSession[sessionID] else { continue }
            snapshot.machines[machineID, default: StoreSnapshot.MachineSnapshot()].sessions.append(session)
            if let list = cachedList(of: sessionID), let items = itemLists[list] {
                snapshot.machines[machineID]?.items[sessionID] = items
                if list.scope != .all { snapshot.machines[machineID]?.itemScopes[sessionID] = list.scope }
                if listsWithOlderItems.contains(list) {
                    snapshot.machines[machineID]?.sessionsWithOlderItems.insert(sessionID)
                }
            }
            if let modules = modulesBySession[sessionID] {
                snapshot.machines[machineID]?.modules[sessionID] = Array(modules.values)
            }
            if let git = gitBySession[sessionID] {
                snapshot.machines[machineID]?.gitStates[sessionID] = git
            }
        }
        for (machineID, projects) in projectsByMachine where !projects.isEmpty {
            snapshot.machines[machineID, default: StoreSnapshot.MachineSnapshot()].projects = Array(projects.values)
        }
        return snapshot
    }
}
