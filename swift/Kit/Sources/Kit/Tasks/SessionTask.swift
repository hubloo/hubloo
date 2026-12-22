import Foundation

/// SessionTask is the task a new session is a chat of, and what the session does for it.
public struct SessionTask: Sendable, Hashable {
    /// id is the id of the task.
    public let id: String
    /// role is the role of the session: a chat, or the small chat of the page of the task.
    public let role: Hubloo_V1_TaskRole
    /// start is what its agent starts on without a word of the user, the service writing its first
    /// message; unspecified for a chat the user writes in first.
    public let start: Hubloo_V1_TaskStart
    /// language is the tag of the language the user reads the app in, "fr" say, which an agent that
    /// starts so speaks; empty otherwise.
    public let language: String

    /// SessionTask makes a session a chat of the task id, or its small chat, its agent starting on start
    /// in language when they are given.
    public init(
        id: String, role: Hubloo_V1_TaskRole = .chat, start: Hubloo_V1_TaskStart = .unspecified, language: String = ""
    ) {
        self.id = id
        self.role = role
        self.start = start
        self.language = language
    }
}

extension Hubloo_V1_Session {
    /// isListed says the lists of the sessions hold it: it is not archived, nor the small chat of a
    /// task, which shows beside the page of its task alone.
    public var isListed: Bool { !archived && taskRole != .panel }

    /// shownTitle is its title as the user reads it: the service gives the sessions that drive an
    /// execution, or review it, one in English, which shows in the language of the user until they
    /// rename it.
    public var shownTitle: String {
        switch (taskRole, title) {
        case (.orchestrator, "Orchestrator"): String(localized: "Orchestrator", bundle: #bundle)
        case (.reviewer, "Reviewer"): String(localized: "Reviewer", bundle: #bundle)
        default: title
        }
    }

    /// smallChatTaskID is the task the session is the small chat of, nil for any other session.
    var smallChatTaskID: String? {
        taskRole == .panel && !archived && !taskID.isEmpty ? taskID : nil
    }
}

extension Store {
    /// smallChatID is the session that is the small chat of the task taskID, nil before its first
    /// message. A view reading it is redrawn as that session comes or goes, not as it changes.
    public func smallChatID(of taskID: String) -> String? {
        smallChatIDs.observed(taskID)
    }

    /// Moves the small chats of the tasks once a session changed from previous to current:
    /// sessionsByID already holds current. A task has one; were it to have two, the latest made
    /// stands.
    func reindexSmallChat(previous: Hubloo_V1_Session?, current: Hubloo_V1_Session?) {
        let (before, after) = (previous?.smallChatTaskID, current?.smallChatTaskID)
        guard before != after else { return }
        for taskID in [before, after].compactMap(\.self) {
            smallChatIDs[taskID] =
                sessionsByID.values.filter { $0.smallChatTaskID == taskID }.max(by: Self.isMadeBefore)?.id
        }
    }

    /// Finds the small chats of the tasks again among every session held.
    func rebuildSmallChats() {
        let chats = sessionsByID.values.filter { $0.smallChatTaskID != nil }.sorted(by: Self.isMadeBefore)
        smallChatIDs.update(to: Dictionary(chats.map { ($0.taskID, $0.id) }) { $1 })
    }

    private nonisolated static func isMadeBefore(_ lhs: Hubloo_V1_Session, _ rhs: Hubloo_V1_Session) -> Bool {
        let (left, right) = (lhs.createTime, rhs.createTime)
        return (left.seconds, left.nanos, lhs.id) < (right.seconds, right.nanos, rhs.id)
    }
}
