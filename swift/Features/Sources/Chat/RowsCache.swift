import Composer
import FeatureCore
import Foundation
import Kit

/// RowsKey is what the rows of a chat are built from.
struct RowsKey: Equatable {
    /// The revision of the items read, nil when they stand in for a list the store does not hold.
    let revision: Int?
    /// The items, kept to compare them only when no revision tells them apart: holding the array
    /// of the store would make it copy its items at each one that comes.
    let items: [Hubloo_V1_Item]?
    let agentID: String
    let pending: [UserRow]
    let queued: [QueuedMessage]
    let agentPrompt: String
    let opening: TaskOpening?
    let agentDirectory: [String: String]
    let showsToolsAndEdits: Bool
}

/// RowsSource is the items the rows of a chat come from, with the revision of their list and how
/// they changed since the revision the rows kept were built from.
struct RowsSource {
    let items: [Hubloo_V1_Item]
    let revision: Int?
    /// How the items changed since a revision of their list; nil when that is not known.
    let change: (Int) -> ItemsChange?
}

/// RowsBuilder builds the rows of a chat, again only from the items that changed: the rows of the
/// items before the last one that closes the groups stay as they were when items come after it,
/// and those from the first message of the user on when a page comes before them. It counts the
/// first rows each build kept, so that the conversation compares only the others.
@MainActor
final class RowsBuilder {
    private var cache: RowsCache?
    /// The revision of the rows, which changes with them.
    private(set) var revision = 0
    /// The number of first rows each recent build kept from the one before.
    private var kept: [(revision: Int, rows: Int)] = []

    /// The ids of the items from the last message of the user on, into which the text streams.
    var itemIDs: Set<String> { cache?.itemIDs ?? [] }
    /// The index of the row that follows the live text among the rows last built.
    var liveRow: Int? { cache?.liveRow }
    /// The cards among the rows last built, by their ids.
    var cards: [String: Hubloo_V1_Card] { cache?.assembled.cards ?? [:] }

    /// The most builds whose kept rows are remembered.
    static let remembered = 16

    /// The rows of the items, built again only when the items, the agent shown, its prompt and the
    /// agents it knows, what the app says of the task, the messages pending or queued, or whether the
    /// work of the agent shows changed.
    func rows(from source: RowsSource, builder: TranscriptBuilder) -> RowList {
        let key = RowsKey(
            revision: source.revision, items: source.revision == nil ? source.items : nil, agentID: builder.agentID,
            pending: builder.pending, queued: builder.queued, agentPrompt: builder.agentPrompt,
            opening: builder.opening, agentDirectory: builder.agentDirectory,
            showsToolsAndEdits: builder.showsToolsAndEdits)
        if let cache, cache.key == key {
            return cache.rows
        }
        let state = ChatSignposts.signposter.beginInterval("BuildTranscript")
        defer { ChatSignposts.signposter.endInterval("BuildTranscript", state) }
        let change = cache?.key.revision.flatMap { old in source.revision.flatMap { _ in source.change(old) } }
        // The cache lets go of its rows assembled, which the new ones then take in place.
        var previous = cache
        cache = nil
        let reused = previous?.reassembled(source.items, key: key, change: change, builder: builder)
        let assembled = reused?.assembled ?? builder.assemble(source.items[...])
        let offset = builder.offset(of: assembled)
        let liveRow = assembled.rows.lastIndex(where: \.isText).map { $0 + offset }
        var keptRows = 0
        if let reused, let previous, previous.offset == offset, previous.key.agentPrompt == key.agentPrompt,
            previous.key.opening == key.opening
        {
            // The rows kept stand where they stood: up to the first message of them a later agent may
            // name, and to the text that followed the live text before or follows it now.
            let unresolved = assembled.unresolved.first { $0 < reused.keptRows } ?? reused.keptRows
            keptRows = min(min(reused.keptRows, unresolved) + offset, previous.liveRow ?? .max, liveRow ?? .max)
        }
        // The rows kept stay in the chunks they share with the rows before; the others are finished
        // after them.
        var rows = keptRows > 0 ? previous?.rows ?? RowList() : RowList()
        rows.removeRows(from: keptRows)
        builder.finish(assembled, into: &rows)
        let next = RowsCache(
            key: key, items: source.items, rows: rows, assembled: assembled, offset: offset, liveRow: liveRow,
            builder: builder, previous: reused.flatMap { _ in previous }, change: change)
        cache = next
        revision += 1
        kept.append((revision, keptRows))
        if kept.count > Self.remembered { kept.removeFirst(kept.count - Self.remembered) }
        return rows
    }

    /// How many first rows stayed as they were through every build since a revision of the rows;
    /// nil when that is not known.
    func keptRows(since old: Int) -> Int? {
        if old == revision { return .max }
        guard let oldest = kept.first?.revision, old >= oldest - 1 else { return nil }
        return kept.filter { $0.revision > old }.map(\.rows).min()
    }
}

/// RowsCache keeps the rows last built and what they came from: the rows assembled, the rows of
/// the items before the last one that closes the groups, the first message of the user, and the
/// ids of the items into which the text streams.
struct RowsCache {
    let key: RowsKey
    let rows: RowList
    private(set) var assembled: AssembledRows
    /// Where the rows assembled stand among the rows: after the one the chat opens on.
    let offset: Int
    /// The index of the row that follows the live text.
    let liveRow: Int?
    /// The ids of the items from the last message of the user on.
    let itemIDs: Set<String>
    /// The index of the last message of the user among the items.
    let turnStart: Int?
    /// The rows of the items before the last one that closes the groups.
    let head: TranscriptPrefix?
    /// The index of the first message of the user among the items, and that of its row.
    let firstMessage: (item: Int, row: Int)?

    /// The rows assembled again from those kept, and how many first rows of the assembly they kept.
    struct Reuse {
        private(set) var assembled: AssembledRows
        let keptRows: Int
    }

    init(
        key: RowsKey, items: [Hubloo_V1_Item], rows: RowList, assembled: AssembledRows, offset: Int, liveRow: Int?,
        builder: TranscriptBuilder, previous: RowsCache?, change: ItemsChange?
    ) {
        self.key = key
        self.rows = rows
        self.assembled = assembled
        self.offset = offset
        self.liveRow = liveRow
        head = builder.prefix(of: items, assembled: assembled)
        firstMessage = builder.firstMessage(of: items, assembled: assembled)
        let turnStart = builder.turnStart(of: items)
        self.turnStart = turnStart
        // Items appended or changed after the start of the turn add their ids to those kept.
        if let previous, let change, change.prepended == 0, previous.turnStart == turnStart,
            let from = change.changedFrom, from >= (turnStart ?? 0)
        {
            itemIDs = previous.itemIDs.union(items[from...].map(\.id))
        } else {
            itemIDs = Set(items[(turnStart ?? 0)...].map(\.id))
        }
    }

    /// The rows of the new items assembled again from those kept: from the last item that closes
    /// the groups on when items came or changed after it, up to the first message of the user when
    /// a page came before them. Nil when the items changed otherwise.
    mutating func reassembled(
        _ items: [Hubloo_V1_Item], key new: RowsKey, change: ItemsChange?, builder: TranscriptBuilder
    ) -> Reuse? {
        // The rows kept name their messages by the agents known when they were assembled, and show
        // the work of the agent or not as the rows did then.
        guard new.agentID == key.agentID, new.agentDirectory == key.agentDirectory,
            new.showsToolsAndEdits == key.showsToolsAndEdits
        else { return nil }
        let reusesHead: Bool
        let reusesFirstMessage: Bool
        let added: Int
        if let change {
            // The item that closes the groups stays too: one coming right before it joins the group
            // it closed.
            reusesHead = change.prepended == 0 && (change.changedFrom ?? .max) > (head?.itemCount ?? .max)
            reusesFirstMessage = change.changedFrom == nil && change.prepended > 0
            added = change.prepended
        } else if let old = key.items {
            // Items that stand in for a list the store does not hold: compared with those kept, the
            // item that closes the groups included.
            reusesHead =
                head.map {
                    items.count > $0.itemCount && old.count > $0.itemCount
                        && Self.same(items[...$0.itemCount], old[...$0.itemCount])
                } ?? false
            added = items.count - old.count
            reusesFirstMessage =
                !reusesHead && added > 0
                && firstMessage.map { Self.same(items[(added + $0.item)...], old[$0.item...]) } ?? false
        } else {
            return nil
        }
        if reusesHead, let head, items.count > head.itemCount {
            // The rows assembled are taken whole, the only copy held: they change in place. The
            // cards they showed name the messages their buttons sent after them.
            var kept = assembled
            assembled = AssembledRows()
            kept.replaceRows(
                from: head.rowCount, with: builder.assemble(items[head.itemCount...], cards: kept.cards))
            return Reuse(assembled: kept, keptRows: head.rowCount)
        }
        if reusesFirstMessage, let firstMessage {
            return Reuse(
                assembled: builder.assemble(items[..<(added + firstMessage.item)])
                    + assembled.suffix(from: firstMessage.row),
                keptRows: 0)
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
