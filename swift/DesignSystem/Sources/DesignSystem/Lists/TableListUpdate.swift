import Foundation

/// TableListItem is a row of a TableList: its identity, and its shape, which sets its height. The
/// rows of one shape share one height, measured once on the first of them, so the list never sizes
/// the rows it holds.
public struct TableListItem<ID: Hashable & Sendable>: Hashable, Sendable {
    /// The identity of the row.
    public let id: ID
    /// The shape of the row: rows of the same shape are as tall.
    public let shape: Int

    /// TableListItem is the row id, of the given shape.
    public init(id: ID, shape: Int = 0) {
        self.id = id
        self.shape = shape
    }
}

/// TableListUpdate is how a list goes from one set of rows to the next: the steps a table animates,
/// or a reload when they would be too many to follow.
public enum TableListUpdate: Equatable, Sendable {
    /// Nothing changed.
    case none
    /// Every row is laid out again, without animation.
    case reload
    /// The rows removed, at their offsets in the old rows; then the rows inserted, at their offsets
    /// in the new rows; and the rows whose shape changed, at their offsets in the new rows.
    case steps(removed: IndexSet, inserted: IndexSet, reshaped: IndexSet)
    /// One row moved from an offset to another, as the table moves it, and the rows whose shape
    /// changed, at their offsets in the new rows.
    case move(source: Int, destination: Int, reshaped: IndexSet)

    /// The changes past which a list reloads rather than animates.
    static let stepLimit = 200

    /// between is the update from the rows old to the rows new.
    public static func between<ID>(_ old: [TableListItem<ID>], _ new: [TableListItem<ID>]) -> TableListUpdate {
        if old == new { return .none }
        let oldIDs = old.map(\.id)
        let newIDs = new.map(\.id)
        guard oldIDs != newIDs else {
            return .steps(removed: [], inserted: [], reshaped: reshaped(old, new))
        }
        // The common change of a long list, one row moving, is found without hashing every id.
        if oldIDs.count == newIDs.count, let move = singleMove(from: oldIDs, to: newIDs) {
            return .move(
                source: move.source, destination: move.destination,
                reshaped: reshaped(old, new, moving: move.source, to: move.destination))
        }
        let oldSet = Set(oldIDs)
        let newSet = Set(newIDs)
        // A list whose ids repeat cannot be followed row by row.
        guard newSet.count == newIDs.count, oldSet.count == oldIDs.count else { return .reload }
        let removed = IndexSet(oldIDs.indices.filter { !newSet.contains(oldIDs[$0]) })
        let inserted = IndexSet(newIDs.indices.filter { !oldSet.contains(newIDs[$0]) })
        let reshapedRows = reshaped(old, new)
        let keptOld = oldIDs.filter(newSet.contains)
        let keptNew = newIDs.filter(oldSet.contains)
        if keptOld == keptNew {
            guard removed.count + inserted.count <= stepLimit else { return .reload }
            return .steps(removed: removed, inserted: inserted, reshaped: reshapedRows)
        }
        // The rows that stay changed their order: one row moving, such as a session going to the
        // top of the recents, is followed; any other reorder reloads.
        guard removed.isEmpty, inserted.isEmpty, let move = singleMove(from: oldIDs, to: newIDs) else { return .reload }
        return .move(source: move.source, destination: move.destination, reshaped: reshapedRows)
    }

    /// singleMove is the one move of a row that turns old into new, the same ids in another order;
    /// nil when it takes more than one.
    private static func singleMove<ID: Equatable>(from old: [ID], to new: [ID]) -> (source: Int, destination: Int)? {
        guard let first = old.indices.first(where: { old[$0] != new[$0] }),
            let last = old.indices.last(where: { old[$0] != new[$0] }), first < last
        else { return nil }
        if old[first] == new[last], old[(first + 1)...last].elementsEqual(new[first..<last]) {
            return (first, last)
        }
        if old[last] == new[first], old[first..<last].elementsEqual(new[(first + 1)...last]) {
            return (last, first)
        }
        return nil
    }

    /// reshaped are the offsets in new of the rows whose shape changed, once the row at source of
    /// old moved to destination: every other row is found by its offset, without hashing.
    private static func reshaped<ID>(
        _ old: [TableListItem<ID>], _ new: [TableListItem<ID>], moving source: Int, to destination: Int
    ) -> IndexSet {
        IndexSet(
            new.indices.filter { index in
                let before: Int
                if index == destination {
                    before = source
                } else if source < destination, (source..<destination).contains(index) {
                    before = index + 1
                } else if destination < source, (destination + 1...source).contains(index) {
                    before = index - 1
                } else {
                    before = index
                }
                return old[before].shape != new[index].shape
            })
    }

    /// reshaped are the offsets in new of the rows of old whose shape changed.
    private static func reshaped<ID>(_ old: [TableListItem<ID>], _ new: [TableListItem<ID>]) -> IndexSet {
        let shapes = Dictionary(old.map { ($0.id, $0.shape) }, uniquingKeysWith: { first, _ in first })
        return IndexSet(new.indices.filter { index in shapes[new[index].id].map { $0 != new[index].shape } ?? false })
    }
}
