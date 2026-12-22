import Foundation
import Kit

extension Navigation {
    /// adjacentColumn is the chat before or after the active one, nil at an end.
    public func adjacentColumn(_ direction: ChatGroups.Direction) -> ChatColumn? {
        let columns = shownColumns
        guard let active = activeColumn, let index = columns.firstIndex(of: active) else { return nil }
        let next = direction == .previous ? index - 1 : index + 1
        return columns.indices.contains(next) ? columns[next] : nil
    }

    /// step opens the session before or after the open one in the sidebar. From the new session, or
    /// a session the sidebar does not list, it opens the first or the last one; at an end, it stays.
    public func step(_ direction: Direction) {
        guard let target = Self.adjacent(to: selectedSessionID, in: visibleSessionIDs, direction) else { return }
        selection = .session(target)
    }

    /// mostRecent returns the session of ids that changed last, among those session gives not
    /// archived, the first by id of those that changed at the same time, as Récents orders them.
    public static func mostRecent(of ids: [String], session: (String) -> Hubloo_V1_Session?) -> String? {
        var latest: (id: String, change: Date)?
        for id in ids {
            guard let candidate = session(id), !candidate.archived else { continue }
            let change = candidate.lastChange
            if let best = latest, best.change > change || (best.change == change && best.id < id) { continue }
            latest = (id, change)
        }
        return latest?.id
    }

    /// adjacent returns the id after or before current in ids, as step moves.
    public static func adjacent(to current: String?, in ids: [String], _ direction: Direction) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let current, let index = ids.firstIndex(of: current) else {
            return direction == .next ? ids.first : ids.last
        }
        switch direction {
        case .previous: return ids[max(index - 1, 0)]
        case .next: return ids[min(index + 1, ids.count - 1)]
        }
    }
}

extension SessionChange {
    /// movesReaderOff says the change takes its session from under the reader: the store forgot
    /// it, or the user archived it. An archive the service made on its own leaves the reader where
    /// they are, and an archived session the store reads, or reads again, was not listed before.
    public var movesReaderOff: Bool {
        guard let current else { return true }
        return current.archived && !current.archivedAutomatically && previous?.archived == false
    }
}
