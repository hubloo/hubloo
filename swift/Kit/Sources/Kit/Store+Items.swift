import Foundation

extension [Hubloo_V1_Item] {
    /// Inserts item at its position, or replaces the item of the same id.
    mutating func upsert(_ item: Hubloo_V1_Item) {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if self[middle].position < item.position { low = middle + 1 } else { high = middle }
        }
        if low < count, self[low].id == item.id {
            self[low] = item
        } else if let index = firstIndex(where: { $0.id == item.id }) {
            self[index] = item
        } else {
            insert(item, at: low)
        }
    }
}

/// The paging of the items of the sessions: the latest page when a session opens, the older ones
/// as the user scrolls back.
extension Store {
    /// Loads the most recent page of the items of a session, which the user opened; the events then
    /// keep it up to date. The cache keeps the pages of the sessions opened most recently.
    public func loadItems(for sessionID: String) async throws {
        _ = try client(for: sessionID)
        openedAt[sessionID] = Date()
        try await loadLatestItems(for: sessionID)
    }

    /// Drops the items held of a session whose items changed in bulk, and reads their latest page
    /// again: positions held may no longer match those of the service.
    func reloadItems(of sessionID: String) {
        guard itemsBySession[sessionID] != nil else { return }
        itemsBySession[sessionID] = nil
        sessionsWithOlderItems.remove(sessionID)
        markItems(of: sessionID)
        Task { try? await self.loadLatestItems(for: sessionID) }
    }

    /// Loads the most recent page of the items of a session, without counting it as opened.
    func loadLatestItems(for sessionID: String) async throws {
        let client = try client(for: sessionID)
        guard loadingLatest[sessionID] == nil else { return }
        let wasLoaded = itemsBySession[sessionID] != nil
        if !wasLoaded { itemsBySession[sessionID] = [] }
        loadingLatest[sessionID] = []
        defer { loadingLatest[sessionID] = nil }
        let page: Hubloo_V1_ListItemsResponse
        do {
            page = try await client.listItems(sessionID)
        } catch {
            if !wasLoaded { itemsBySession[sessionID] = nil }
            throw error
        }
        let touched = loadingLatest[sessionID] ?? []
        var items = itemsBySession[sessionID] ?? []
        // A page that does not reach the items held leaves a hole between them: it replaces them.
        if page.hasMore_p, let newest = items.last, let oldest = page.items.first, oldest.position > newest.position {
            items = items.filter { touched.contains($0.id) }
            sessionsWithOlderItems.insert(sessionID)
        } else if !wasLoaded, page.hasMore_p {
            sessionsWithOlderItems.insert(sessionID)
        }
        for item in page.items where !touched.contains(item.id) {
            items.upsert(item)
            dropLiveText(of: item)
            reconcile(item)
        }
        itemsBySession[sessionID] = items
        markItems(of: sessionID)
    }

    /// Loads the page of items before the oldest loaded of a session.
    public func loadOlderItems(for sessionID: String) async throws {
        let client = try client(for: sessionID)
        guard sessionsWithOlderItems.contains(sessionID), !loadingOlder.contains(sessionID),
            let oldest = itemsBySession[sessionID]?.first
        else { return }
        loadingOlder.insert(sessionID)
        defer { loadingOlder.remove(sessionID) }
        let page = try await client.listItems(sessionID, before: oldest.position)
        var items = itemsBySession[sessionID] ?? []
        let known = Set(items.map(\.id))
        for item in page.items where !known.contains(item.id) {
            items.upsert(item)
        }
        itemsBySession[sessionID] = items
        if !page.hasMore_p { sessionsWithOlderItems.remove(sessionID) }
        markItems(of: sessionID)
    }
}
