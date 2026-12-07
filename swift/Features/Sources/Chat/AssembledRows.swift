import Foundation
import Kit

/// AssembledRows is the rows of a run of items, before the live text and the messages not received
/// yet are added, with what naming the recipients of their messages needs: the sub-agents the run
/// started, by their handles, the cards it showed, by their ids, and where its messages to an agent
/// not named yet, or from a button of a card not seen yet, stand. Rows built from runs held apart
/// join with `+`, so naming them costs as many lookups as messages left unnamed, never a walk over
/// every row.
struct AssembledRows {
    var rows: [TranscriptRow] = []
    /// The indices of the messages whose recipient no sub-agent seen before them named, and of the
    /// messages of the user whose card no row before them showed.
    var unresolved: [Int] = []
    /// What messages call the sub-agents the rows started, by their handles.
    var directory: [String: String] = [:]
    /// The cards the rows showed, by their ids, which name the buttons the messages of the user
    /// stand for.
    var cards: [String: Hubloo_V1_Card] = [:]

    /// The rows of two runs, one after the other: the agents and the cards of the later one win.
    static func + (lhs: AssembledRows, rhs: AssembledRows) -> AssembledRows {
        var directory = lhs.directory
        directory.merge(rhs.directory) { _, new in new }
        return AssembledRows(
            rows: lhs.rows + rhs.rows, unresolved: lhs.unresolved + rhs.unresolved.map { $0 + lhs.rows.count },
            directory: directory, cards: lhs.cards.merging(rhs.cards) { _, new in new })
    }

    /// The rows before count. Their directory keeps the agents and the cards of every row: an agent
    /// the later rows started names a message the earlier ones sent once they come back.
    func prefix(_ count: Int) -> AssembledRows {
        AssembledRows(
            rows: Array(rows[..<count]), unresolved: unresolved.filter { $0 < count }, directory: directory,
            cards: cards)
    }

    /// Keeps the rows before count and puts those of a later run after them, in place: the agents
    /// and the cards of the later run win, as with `+`.
    mutating func replaceRows(from count: Int, with later: AssembledRows) {
        rows.removeSubrange(count...)
        rows += later.rows
        unresolved = unresolved.filter { $0 < count } + later.unresolved.map { $0 + count }
        directory.merge(later.directory) { _, new in new }
        cards.merge(later.cards) { _, new in new }
    }

    /// The rows from start on.
    func suffix(from start: Int) -> AssembledRows {
        AssembledRows(
            rows: Array(rows[start...]), unresolved: unresolved.filter { $0 >= start }.map { $0 - start },
            directory: directory, cards: cards)
    }

    /// The row with what it names resolved, for a row still unnamed among these rows: the recipient
    /// of a message, by the agents of these rows, then by those known; the button of a card a
    /// message of the user stands for, by the cards of these rows.
    func resolved(_ row: TranscriptRow, known: [String: String]) -> TranscriptRow {
        switch row {
        case .peerMessage(let message):
            let resolved = message.resolved { directory[$0] ?? known[$0] }
            return resolved != message ? .peerMessage(resolved) : row
        case .user(let user):
            let named = user.naming(in: cards)
            return named != user ? .user(named) : row
        default:
            return row
        }
    }
}
