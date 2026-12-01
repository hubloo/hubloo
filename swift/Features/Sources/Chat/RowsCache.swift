import Composer
import Foundation
import Kit

/// RowsKey is what the rows of a chat are built from.
struct RowsKey: Equatable {
    let items: [Hubloo_V1_Item]
    let agentID: String
    let pending: [UserRow]
    let queued: [QueuedMessage]
    let agentPrompt: String
    let agentDirectory: [String: String]
}

/// RowsCache keeps the rows last built and the items they came from, with the rows of the items
/// before the last message of the user and after the first, which items appended after them or
/// pages loaded before them leave as they were: a message of the user closes the groups before it.
struct RowsCache {
    let key: RowsKey
    let rows: [TranscriptRow]
    let assembled: AssembledRows
    /// The ids of the items from the last message of the user on.
    let itemIDs: Set<String>
    /// The rows of the items before the last message of the user.
    let head: TranscriptPrefix?
    /// The index of the first message of the user among the items, and that of its row.
    let firstMessage: (item: Int, row: Int)?

    init(key: RowsKey, rows: [TranscriptRow], assembled: AssembledRows, builder: TranscriptBuilder) {
        self.key = key
        self.rows = rows
        self.assembled = assembled
        head = builder.prefix(of: key.items, assembled: assembled)
        firstMessage = builder.firstMessage(of: key.items, assembled: assembled)
        // The text streams into the items of the last turn alone: the ids of those are enough to
        // tell an item known from one not received yet.
        itemIDs = Set(key.items[(head?.itemCount ?? 0)...].map(\.id))
    }

    private init(copying cache: RowsCache, key: RowsKey) {
        self.key = key
        rows = cache.rows
        assembled = cache.assembled
        itemIDs = cache.itemIDs
        head = cache.head
        firstMessage = cache.firstMessage
    }

    /// The same rows, of items held in another array.
    func with(key: RowsKey) -> RowsCache {
        RowsCache(copying: self, key: key)
    }

    /// The rows of the new items built again from the rows kept: from the last message of the user
    /// on when items were appended, up to the first one when a page came before them. Nil when the
    /// items changed otherwise.
    func reassembled(for new: RowsKey, with builder: TranscriptBuilder) -> AssembledRows? {
        // The rows kept name their messages by the agents known when they were assembled.
        guard new.agentID == key.agentID, new.agentDirectory == key.agentDirectory else { return nil }
        let old = key.items
        if let head, new.items.count >= head.itemCount,
            Self.same(new.items[..<head.itemCount], old[..<head.itemCount])
        {
            return head.rows + builder.assemble(new.items[head.itemCount...])
        }
        if let firstMessage, new.items.count > old.count {
            let added = new.items.count - old.count
            let kept = old[firstMessage.item...]
            if Self.same(new.items[(added + firstMessage.item)...], kept) {
                return builder.assemble(new.items[..<(added + firstMessage.item)])
                    + assembled.suffix(from: firstMessage.row)
            }
        }
        return nil
    }

    /// Whether two runs of items are the same: their memory first, item by item otherwise.
    private static func same(_ left: ArraySlice<Hubloo_V1_Item>, _ right: ArraySlice<Hubloo_V1_Item>) -> Bool {
        SameStorage.same(left, right) || left == right
    }
}

/// ScopedItems keeps the items of a scope filtered from those of every agent, filtering again only
/// when the scope or the array of every agent changes.
@MainActor
final class ScopedItems {
    private var scope: ItemScope?
    private var source: [Hubloo_V1_Item] = []
    private var items: [Hubloo_V1_Item] = []

    /// The items of all that scope holds.
    func items(in scope: ItemScope, of all: [Hubloo_V1_Item]) -> [Hubloo_V1_Item] {
        if self.scope == scope, SameStorage.same(source[...], all[...]) { return items }
        self.scope = scope
        source = all
        items =
            switch scope {
            case .all: all
            case .main: all.filter { $0.agentID.isEmpty }
            case .agent(let agentID): all.filter { $0.agentID == agentID }
            }
        return items
    }
}
