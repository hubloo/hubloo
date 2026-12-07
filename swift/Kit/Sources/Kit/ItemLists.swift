import Foundation

/// ItemsChange is how a list of items changed since a revision of it: the items put before the
/// first, and the index, in the list as it stands, of the first item inserted or replaced after
/// them, nil when none was. The items before that index, past those put before, are those of the
/// revision, so a reader of a long session rebuilds what it shows of the changed end alone, without
/// comparing the thousands of items before it.
public struct ItemsChange: Equatable, Sendable {
    public let prepended: Int
    public let changedFrom: Int?

    public init(prepended: Int, changedFrom: Int?) {
        self.prepended = prepended
        self.changedFrom = changedFrom
    }
}

/// ItemLists holds the lists of items of the Store, each observed on its own, and how each changed,
/// revision after revision: an item inserted or replaced, a page put before the others, or the list
/// set whole, which tells nothing of what changed. A class, as the observed entries it holds: a
/// reader told of a change reads the lists again while the write goes on.
@MainActor
final class ItemLists {
    private let lists = ObservedEntries<ItemList, [Hubloo_V1_Item]>()
    private var edits: [ItemList: Edits] = [:]
    /// The ids each list holds, from the first item that came to it since it was set whole: an
    /// item that comes is told apart from those held without comparing it with each of them, tens
    /// of thousands in a long session.
    private var heldIDs: [ItemList: Set<String>] = [:]
    /// The last revision given, across every list: a list set again never takes a revision it had.
    private var revision = 0

    /// The edits of a list since it was last set whole, the oldest let go past a number.
    private struct Edits {
        /// The revision the list was set whole at: nothing is known of the changes before it.
        var base: Int
        var log: [(revision: Int, edit: Edit)] = []
    }

    private enum Edit {
        case changed(from: Int)
        case prepended(Int)
    }

    /// The most edits a list remembers: a reader further behind reads the list whole.
    static let remembered = 256

    var keys: Dictionary<ItemList, [Hubloo_V1_Item]>.Keys { lists.keys }

    /// The items of a list, observed: the reader is told when that list alone changes.
    func observed(_ list: ItemList) -> [Hubloo_V1_Item]? {
        lists.observed(list)
    }

    /// The items of a list; setting them, or nil, tells nothing of what changed.
    subscript(list: ItemList) -> [Hubloo_V1_Item]? {
        get { lists[list] }
        set {
            lists[list] = newValue
            heldIDs[list] = nil
            revision += 1
            edits[list] = newValue == nil ? nil : Edits(base: revision)
        }
    }

    /// The item of a list with id, looked for from the newest: the items being written are the last.
    func item(_ id: String, in list: ItemList) -> Hubloo_V1_Item? {
        if let held = heldIDs[list], !held.contains(id) { return nil }
        return lists[list]?.last { $0.id == id }
    }

    /// Inserts an item at its position in a list, or replaces the item of the same id.
    func upsert(_ item: Hubloo_V1_Item, in list: ItemList) {
        let isNew = heldIDs[list, default: Set((lists[list] ?? []).lazy.map(\.id))].insert(item.id).inserted
        let index = lists[list, default: []].upsert(item, mayBeHeld: !isNew)
        record(.changed(from: index), in: list)
    }

    /// Puts items, all older than those of a list, before them.
    func prepend(_ older: [Hubloo_V1_Item], in list: ItemList) {
        guard !older.isEmpty else { return }
        lists[list] = older + (lists[list] ?? [])
        heldIDs[list]?.formUnion(older.lazy.map(\.id))
        record(.prepended(older.count), in: list)
    }

    private func record(_ edit: Edit, in list: ItemList) {
        revision += 1
        var kept = edits[list] ?? Edits(base: revision)
        kept.log.append((revision, edit))
        if kept.log.count > Self.remembered {
            kept.base = kept.log[kept.log.count - Self.remembered - 1].revision
            kept.log.removeFirst(kept.log.count - Self.remembered)
        }
        edits[list] = kept
    }

    /// The revision of a list as it stands, nil when it is not held.
    func revision(of list: ItemList) -> Int? {
        guard lists[list] != nil, let kept = edits[list] else { return nil }
        return kept.log.last?.revision ?? kept.base
    }

    /// How a list changed since a revision of it; nil when that is not known: the list was set
    /// whole since, or the revision is older than the edits it remembers.
    func change(of list: ItemList, since old: Int) -> ItemsChange? {
        guard let kept = edits[list], old >= kept.base else { return nil }
        var prepended = 0
        var changedFrom: Int?
        for (revision, edit) in kept.log where revision > old {
            switch edit {
            case .prepended(let count):
                prepended += count
                changedFrom = changedFrom.map { $0 + count }
            case .changed(let index):
                changedFrom = min(changedFrom ?? index, index)
            }
        }
        return ItemsChange(prepended: prepended, changedFrom: changedFrom)
    }
}
