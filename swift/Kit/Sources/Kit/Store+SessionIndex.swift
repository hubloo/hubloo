import Foundation

/// The orders the UI reads of the sessions, kept up to date one change at a time: a user holds
/// thousands of sessions, most of them archived imports, and a session changes many times a second
/// while its agent works, so nothing walks or sorts them all on a change.
extension Store {
    /// The session that answers for the machine machineID, any machine when nil: the most recently
    /// changed, one neither archived nor imported when there is one, never a sub-agent. Reading it
    /// follows that answer only, not every change of the sessions.
    public func latestSessionID(on machineID: String?) -> String? {
        latestSessionIDs.observed(machineID ?? "")
    }

    /// Every session, the archived ones included, in no order: cheaper than sessions(includeArchived:)
    /// where the order does not matter.
    public func unorderedSessions() -> [Hubloo_V1_Session] {
        Array(sessionsByID.observedAll().values)
    }

    /// isListedBefore orders the sessions as the lists show them: the most recently changed first,
    /// then by id.
    nonisolated static func isListedBefore(_ lhs: Hubloo_V1_Session, _ rhs: Hubloo_V1_Session) -> Bool {
        let left = lhs.updateTime
        let right = rhs.updateTime
        if left != right {
            return (left.seconds, left.nanos) > (right.seconds, right.nanos)
        }
        return lhs.id < rhs.id
    }

    /// answersBefore tells whether lhs answers for its machine rather than rhs: one neither archived
    /// nor imported first, then the most recently changed, then the smaller id.
    nonisolated static func answersBefore(_ lhs: Hubloo_V1_Session, _ rhs: Hubloo_V1_Session) -> Bool {
        let lhsRank = (lhs.archived || lhs.imported) ? 0 : 1
        let rhsRank = (rhs.archived || rhs.imported) ? 0 : 1
        if lhsRank != rhsRank { return lhsRank > rhsRank }
        let left = lhs.updateTime
        let right = rhs.updateTime
        if left != right {
            return (left.seconds, left.nanos) > (right.seconds, right.nanos)
        }
        return lhs.id < rhs.id
    }

    /// Builds the orders again from every session held.
    func rebuildSessionIndex() {
        activeSessionList = sessionsByID.values.filter(\.isListed).sorted(by: Self.isListedBefore)
        rebuildSmallChats()
        var latest: [String: String] = [:]
        for session in sessionsByID.values where session.parentSessionID.isEmpty {
            for key in [session.machineID, ""] {
                if let best = latest[key].flatMap({ sessionsByID[$0] }), !Self.answersBefore(session, best) {
                    continue
                }
                latest[key] = session.id
            }
        }
        latestSessionIDs.update(to: latest)
    }

    /// Moves a session in the orders once it changed from previous to current, nil when it was not
    /// held or is forgotten. sessionsByID already holds current.
    func reindex(previous: Hubloo_V1_Session?, current: Hubloo_V1_Session?) {
        reindexActive(previous: previous, current: current)
        reindexLatest(previous: previous, current: current)
        reindexSmallChat(previous: previous, current: current)
    }

    private func reindexActive(previous: Hubloo_V1_Session?, current: Hubloo_V1_Session?) {
        var list = activeSessionList
        var changed = false
        if let previous, previous.isListed {
            let index = Self.insertionIndex(of: previous, in: list)
            if index < list.count, list[index].id == previous.id {
                list.remove(at: index)
                changed = true
            } else if let found = list.firstIndex(where: { $0.id == previous.id }) {
                list.remove(at: found)
                changed = true
            }
        }
        if let current, current.isListed {
            list.insert(current, at: Self.insertionIndex(of: current, in: list))
            changed = true
        }
        if changed { activeSessionList = list }
    }

    /// insertionIndex is where session goes in list, which isListedBefore orders.
    private static func insertionIndex(of session: Hubloo_V1_Session, in list: [Hubloo_V1_Session]) -> Int {
        var low = 0
        var high = list.count
        while low < high {
            let middle = (low + high) / 2
            if isListedBefore(list[middle], session) {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    private func reindexLatest(previous: Hubloo_V1_Session?, current: Hubloo_V1_Session?) {
        guard let session = current ?? previous, session.parentSessionID.isEmpty else { return }
        var latest = latestSessionIDs.dictionary
        for key in [session.machineID, ""] {
            let best = latest[key]
            let answering = best.flatMap { sessionsByID[$0] }
            if let current, answering.map({ Self.answersBefore(current, $0) }) ?? true {
                latest[key] = current.id
            } else if best == session.id {
                // The session that answered changed: it still answers unless it fell behind what it
                // was, archived or forgotten; then the others are walked, which is rare.
                if let current, let previous, !Self.answersBefore(previous, current) { continue }
                latest[key] = bestSession(on: key.isEmpty ? nil : key)
            }
        }
        latestSessionIDs.update(to: latest)
    }

    private func bestSession(on machineID: String?) -> String? {
        var best: Hubloo_V1_Session?
        for session in sessionsByID.values
        where session.parentSessionID.isEmpty && (machineID == nil || session.machineID == machineID) {
            if let current = best, !Self.answersBefore(session, current) { continue }
            best = session
        }
        return best?.id
    }
}
