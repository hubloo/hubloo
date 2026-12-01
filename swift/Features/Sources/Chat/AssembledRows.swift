import Foundation

/// AssembledRows is the rows of a run of items, before the live text and the messages not received
/// yet are added, with what naming the recipients of their messages needs: the sub-agents the run
/// started, by their handles, and where its messages to an agent not named yet stand. Rows built
/// from runs held apart join with `+`, so naming the recipients costs as many lookups as messages
/// left unnamed, never a walk over every row.
struct AssembledRows {
    var rows: [TranscriptRow] = []
    /// The indices of the messages whose recipient no sub-agent seen before them named.
    var unresolved: [Int] = []
    /// What messages call the sub-agents the rows started, by their handles.
    var directory: [String: String] = [:]

    /// The rows of two runs, one after the other: the agents of the later one win.
    static func + (lhs: AssembledRows, rhs: AssembledRows) -> AssembledRows {
        var directory = lhs.directory
        directory.merge(rhs.directory) { _, new in new }
        return AssembledRows(
            rows: lhs.rows + rhs.rows, unresolved: lhs.unresolved + rhs.unresolved.map { $0 + lhs.rows.count },
            directory: directory)
    }

    /// The rows before count. Their directory keeps the agents of every row: an agent the later
    /// rows started names a message the earlier ones sent once they come back.
    func prefix(_ count: Int) -> AssembledRows {
        AssembledRows(rows: Array(rows[..<count]), unresolved: unresolved.filter { $0 < count }, directory: directory)
    }

    /// Keeps the rows before count and puts those of a later run after them, in place: the agents
    /// of the later run win, as with `+`.
    mutating func replaceRows(from count: Int, with later: AssembledRows) {
        rows.removeSubrange(count...)
        rows += later.rows
        unresolved = unresolved.filter { $0 < count } + later.unresolved.map { $0 + count }
        directory.merge(later.directory) { _, new in new }
    }

    /// The rows from start on.
    func suffix(from start: Int) -> AssembledRows {
        AssembledRows(
            rows: Array(rows[start...]), unresolved: unresolved.filter { $0 >= start }.map { $0 - start },
            directory: directory)
    }

    /// Names the recipients of the messages still unnamed among rows, which hold these rows from
    /// offset on: by the agents of these rows, then by those known.
    func resolve(_ rows: inout [TranscriptRow], offset: Int, known: [String: String]) {
        for index in unresolved {
            guard case .peerMessage(let message) = rows[index + offset] else { continue }
            let resolved = message.resolved { directory[$0] ?? known[$0] }
            if resolved != message { rows[index + offset] = .peerMessage(resolved) }
        }
    }
}
