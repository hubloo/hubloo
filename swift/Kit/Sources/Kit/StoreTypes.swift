import Foundation
import Observation

/// PendingMessage is a message the user sent that no item of the service reflects yet: the one
/// thing the app shows before the service confirms it.
public struct PendingMessage: Sendable, Equatable, Identifiable {
    /// The identifier the app gave the message, which the item of the service carries back.
    public let clientMessageID: String
    public let sessionID: String
    public let text: String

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
        /// The session ids whose older items remain on the service.
        public var sessionsWithOlderItems: Set<String>
        /// The states of the modules per session id.
        public var modules: [String: [Hubloo_V1_ModuleState]]
        /// When the user last opened each session whose items are loaded, by session id.
        public var openedAt: [String: Date]
        /// The sequence of the last event applied: the stream resumes after it.
        public var cursor: Int64
        /// The identity the service gave itself in Hello; the cursor is only valid with it.
        public var identity: String

        public init(
            sessions: [Hubloo_V1_Session] = [], items: [String: [Hubloo_V1_Item]] = [:],
            sessionsWithOlderItems: Set<String> = [], modules: [String: [Hubloo_V1_ModuleState]] = [:],
            cursor: Int64 = 0, identity: String = "", openedAt: [String: Date] = [:]
        ) {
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
}

extension Store {
    /// What the store holds, for a cache to save.
    public func snapshot() -> StoreSnapshot {
        var snapshot = StoreSnapshot()
        for (machineID, cursor) in cursors {
            snapshot.machines[machineID] = StoreSnapshot.MachineSnapshot(cursor: cursor)
        }
        for (sessionID, session) in sessionsByID {
            guard let machineID = machineOfSession[sessionID] else { continue }
            snapshot.machines[machineID, default: StoreSnapshot.MachineSnapshot()].sessions.append(session)
            if let items = itemsBySession[sessionID] {
                snapshot.machines[machineID]?.items[sessionID] = items
            }
            if sessionsWithOlderItems.contains(sessionID) {
                snapshot.machines[machineID]?.sessionsWithOlderItems.insert(sessionID)
            }
            if let modules = modulesBySession[sessionID] {
                snapshot.machines[machineID]?.modules[sessionID] = Array(modules.values)
            }
        }
        return snapshot
    }
}
