import Foundation

/// ItemScope names a list of the items of a session that the Store pages on its own: every item,
/// those of the session's own agent, or those of one sub-agent. An imported conversation stores the
/// items of its sub-agents after all those of its own agent: the chat of the session pages `.main`,
/// so it never reads them, and the chat of a sub-agent pages `.agent(id)`.
public enum ItemScope: Hashable, Sendable {
    /// Every item of the session, whatever its agent.
    case all
    /// The items of the session's own agent, those with no agent id.
    case main
    /// The items of one sub-agent, by the agent id of its items: the id of the call that started it.
    case agent(String)

    /// Whether the list holds item.
    func holds(_ item: Hubloo_V1_Item) -> Bool {
        switch self {
        case .all: true
        case .main: item.agentID.isEmpty
        case .agent(let agentID): item.agentID == agentID
        }
    }

    /// The scopes of the lists that hold item.
    static func lists(holding item: Hubloo_V1_Item) -> [ItemScope] {
        [.all, item.agentID.isEmpty ? .main : .agent(item.agentID)]
    }
}

/// ItemList names one list of items the Store holds: a scope of a session.
struct ItemList: Hashable {
    let sessionID: String
    let scope: ItemScope
}

extension [Hubloo_V1_Item] {
    /// Inserts item at its position, or replaces the item of the same id; the index it took. An
    /// item the caller knows is not held (mayBeHeld false) is inserted without being looked for
    /// among the others, which a long session would compare one by one.
    @discardableResult
    mutating func upsert(_ item: Hubloo_V1_Item, mayBeHeld: Bool = true) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if self[middle].position < item.position { low = middle + 1 } else { high = middle }
        }
        if low < count, self[low].id == item.id {
            self[low] = item
            return low
        } else if mayBeHeld, let index = firstIndex(where: { $0.id == item.id }) {
            self[index] = item
            return index
        } else {
            insert(item, at: low)
            return low
        }
    }
}

/// The paging of the items of the sessions: the latest page when a session opens, the older ones
/// as the user scrolls back, each list of a session on its own.
extension Store {
    /// Applies an item of an event to the lists held that hold it: every agent's, and its own agent's.
    /// A new item before the window of a list with older items left stays out of it: the page before
    /// the window ends before the oldest item read, so the items in between would never be read. An
    /// item after it is applied, even before the oldest item held, which the page will not bring.
    func apply(_ item: Hubloo_V1_Item) {
        settleLiveText(of: item)
        reconcile(item)
        keepContextWindow(of: item)
        for scope in ItemScope.lists(holding: item) {
            let list = ItemList(sessionID: item.sessionID, scope: scope)
            guard itemLists[list] != nil else { continue }
            if listsWithOlderItems.contains(list),
                let oldest = olderBefore[list] ?? itemLists[list]?.first?.position, item.position < oldest
            {
                continue
            }
            loadingLatest[list]?.insert(item.id)
            itemLists.upsert(item, in: list)
            if list == cachedList(of: item.sessionID) { markItem(item) }
        }
    }

    /// Loads the most recent page of the items of a session in scope, which the user opened; the
    /// events then keep it up to date. The cache keeps the pages of the sessions opened most
    /// recently: of their own agent when it is loaded, of every agent otherwise.
    public func loadItems(for sessionID: String, scope: ItemScope = .all) async throws {
        _ = try client(for: sessionID)
        openedAt[sessionID] = Date()
        try await loadLatestItems(of: ItemList(sessionID: sessionID, scope: scope))
    }

    /// Whether the latest items of a session in scope were read, even when it has none: a list its first
    /// read has not filled yet holds none either.
    public func hasReadItems(for sessionID: String, scope: ItemScope) -> Bool {
        let list = ItemList(sessionID: sessionID, scope: scope)
        guard let items = itemLists[list] else { return false }
        return !items.isEmpty || loadingLatest[list] == nil
    }

    /// Whether a list of the items of the session is held.
    func holdsItems(of sessionID: String) -> Bool {
        itemLists.keys.contains { $0.sessionID == sessionID }
    }

    /// Drops the items held of a session whose items changed in bulk, and reads the latest page of
    /// each of its lists again: positions held may no longer match those of the service.
    func reloadItems(of sessionID: String) {
        let lists = itemLists.keys.filter { $0.sessionID == sessionID }
        guard !lists.isEmpty else { return }
        for list in lists {
            itemLists[list] = nil
            listsWithOlderItems.remove(list)
            olderBefore[list] = nil
        }
        markItems(of: sessionID)
        for list in lists {
            Task { try? await self.loadLatestItems(of: list) }
        }
    }

    /// Loads the most recent page of a list, without counting its session as opened.
    func loadLatestItems(of list: ItemList) async throws {
        let client = try client(for: list.sessionID)
        guard loadingLatest[list] == nil else { return }
        let wasLoaded = itemLists[list] != nil
        if !wasLoaded { itemLists[list] = [] }
        loadingLatest[list] = []
        defer { loadingLatest[list] = nil }
        let page: Hubloo_V1_ListItemsResponse
        do {
            page = try await client.listItems(list.sessionID, scope: list.scope)
        } catch {
            if !wasLoaded { itemLists[list] = nil }
            throw error
        }
        let touched = loadingLatest[list] ?? []
        var items = itemLists[list] ?? []
        // A service that does not know scopes answers with every agent's items: the list keeps its own.
        let fetched = page.items.filter(list.scope.holds)
        // A page that does not reach the items held leaves a hole between them: it replaces them.
        let oldestRead = page.items.first?.position
        if page.hasMore_p, let newest = items.last, let oldestRead, oldestRead > newest.position {
            items = items.filter { touched.contains($0.id) }
            listsWithOlderItems.insert(list)
            olderBefore[list] = oldestRead
        } else if !wasLoaded {
            if page.hasMore_p { listsWithOlderItems.insert(list) }
            olderBefore[list] = oldestRead
        }
        for item in fetched where !touched.contains(item.id) {
            items.upsert(item)
            settleLiveText(of: item)
            reconcile(item)
            keepContextWindow(of: item)
        }
        itemLists[list] = items
        markItems(of: list.sessionID)
    }

    /// The revision of the items of a session in scope, which changes with them; nil until they load.
    public func itemsRevision(for sessionID: String, scope: ItemScope = .all) -> Int? {
        itemLists.revision(of: ItemList(sessionID: sessionID, scope: scope))
    }

    /// How the items of a session in scope changed since a revision of them; nil when that is not
    /// known, and they are to be read whole.
    public func itemsChange(for sessionID: String, scope: ItemScope = .all, since revision: Int) -> ItemsChange? {
        itemLists.change(of: ItemList(sessionID: sessionID, scope: scope), since: revision)
    }

    /// Loads the page of items of a session in scope before the oldest one read. A service that
    /// does not know scopes answers with every agent's items, which may hold none of the list: the
    /// next page ends before the oldest item read rather than the oldest one held.
    public func loadOlderItems(for sessionID: String, scope: ItemScope = .all) async throws {
        let client = try client(for: sessionID)
        let list = ItemList(sessionID: sessionID, scope: scope)
        guard listsWithOlderItems.contains(list), !loadingOlder.contains(list),
            let before = olderBefore[list] ?? itemLists[list]?.first?.position
        else { return }
        loadingOlder.insert(list)
        defer { loadingOlder.remove(list) }
        let page = try await client.listItems(sessionID, before: before, scope: scope)
        let held = itemLists[list] ?? []
        let older = page.items.filter(scope.holds).sorted { $0.position < $1.position }
        if let newest = older.last, let oldest = held.first, newest.position < oldest.position {
            // A page wholly older than the items held goes before them at once: a long session pages
            // back without moving its items once per item of the page.
            itemLists.prepend(older, in: list)
        } else {
            var items = held
            let known = Set(items.map(\.id))
            // A page that holds an id twice puts it once, the later replacing the earlier.
            var inserted: Set<String> = []
            for item in older where !known.contains(item.id) {
                items.upsert(item, mayBeHeld: !inserted.insert(item.id).inserted)
            }
            itemLists[list] = items
        }
        olderBefore[list] = page.items.first?.position ?? before
        if !page.hasMore_p { listsWithOlderItems.remove(list) }
        markItems(of: sessionID)
    }
}
