import Foundation

/// What the UI reads of the sessions. A read of one session observes that session alone, and only
/// the part of it read.
extension Store {
    /// The sessions of every machine the lists hold (isListed), the most recently changed first; with
    /// includeArchived, every session held, the archived ones and the small chats of the tasks too.
    public func sessions(includeArchived: Bool = false) -> [Hubloo_V1_Session] {
        guard includeArchived else { return activeSessionList }
        return sessionsByID.observedAll().values
            .sorted(by: Self.isListedBefore)
    }

    /// The session sessionID.
    public func session(_ sessionID: String) -> Hubloo_V1_Session? {
        sessionsByID.observed(sessionID)
    }

    /// The machine the session sessionID runs on.
    public func machine(of sessionID: String) -> String? {
        machineOfSession.observed(sessionID)
    }

    /// The loaded items of a session in scope, by position; nil until loadItems(for:scope:).
    public func items(for sessionID: String, scope: ItemScope = .all) -> [Hubloo_V1_Item]? {
        itemLists.observed(ItemList(sessionID: sessionID, scope: scope))
    }

    /// The items of the session's own agent the store holds, by position: its `.main` list, or until
    /// that one loads, those of its list of every agent, which a cache written before the store paged
    /// by agent may hold; empty when it holds neither.
    public func ownItems(of sessionID: String) -> [Hubloo_V1_Item] {
        if let items = items(for: sessionID, scope: .main) { return items }
        return items(for: sessionID)?.filter { $0.agentID.isEmpty } ?? []
    }

    /// Whether older items of a session in scope remain on the service.
    public func hasOlderItems(for sessionID: String, scope: ItemScope = .all) -> Bool {
        listsWithOlderItems.observedContains(ItemList(sessionID: sessionID, scope: scope))
    }

    /// The messages of the user the service has not reflected yet, in the order they were sent.
    public func pendingMessages(for sessionID: String) -> [PendingMessage] {
        pending.observed(sessionID) ?? []
    }

    /// The live state of a session. A view reading it is redrawn by the changes of that session only.
    public func liveState(for sessionID: String) -> LiveState {
        LiveState(activity: activities.observed(sessionID), text: liveText.observed(sessionID) ?? [:])
    }

    /// What the agent of a session does, when the service said. A view reading it is redrawn when
    /// the activity changes, not by the text streamed.
    public func activity(for sessionID: String) -> Hubloo_V1_Activity? {
        activities.observed(sessionID)
    }

    /// The number of sessions whose live state is held, for the tests.
    var liveSessionCount: Int { Set(liveText.keys).union(activities.keys).count }
}
