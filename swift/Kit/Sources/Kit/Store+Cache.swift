import Foundation

/// CacheDirt is what changed in a Store since its last write to its cache: the ids only, the
/// values are read from the store when the batch is written.
struct CacheDirt {
    struct Machine {
        var replaces = false
        var identity = false
        var cursor = false
        var sessions: Set<String> = []
        var removedSessions: Set<String> = []
        /// The sessions whose whole page is written.
        var items: Set<String> = []
        /// The items added or changed per session, written into the page held.
        var changedItems: [String: Set<String>] = [:]
        var modules: Set<String> = []
        /// The sessions whose git state changed.
        var git: Set<String> = []
        /// The projects added or changed.
        var projects: Set<String> = []
    }

    var forgottenMachines: Set<String> = []
    var machines: [String: Machine] = [:]

    var isEmpty: Bool { forgottenMachines.isEmpty && machines.isEmpty }
}

/// The writes of the store to its cache. Every change marks what it touched; the marks are written
/// together a while later, off the main actor, each batch after the one before.
extension Store {
    /// How many of the latest items of a session the cache holds: a page of the service.
    static let cachedItemsPerSession = 100

    /// Opens a store on what cache holds, so the app shows it at once, and keeps cache up to date.
    public static func load(from cache: any Cache) async -> Store {
        Store(snapshot: await cache.load(), cache: cache)
    }

    /// Shows what the cache holds of the machines the store neither holds nor follows yet. The app
    /// makes its store at once and calls it before it connects: the sessions show before the
    /// service answers, and the connection resumes after the cursor of the cache rather than read
    /// every session again.
    public func restoreCache() async {
        guard let cache else { return }
        let snapshot = await cache.load()
        var unknown = StoreSnapshot()
        for (machineID, machine) in snapshot.machines
        where machines[machineID] == nil && cursors[machineID] == nil && identities[machineID] == nil {
            unknown.machines[machineID] = machine
        }
        hold(unknown)
    }

    /// Forgets every machine the store holds or follows but those of kept, in the cache too. The
    /// cache may hold a machine the app no longer follows, such as the service of this Mac before
    /// its data was wiped: its sessions would stay on screen with no service to answer for them.
    public func forgetMachines(except kept: Set<String>) async {
        let held = Set(machineOfSession.values).union(cursors.keys).union(identities.keys).union(machines.keys)
        for machineID in held.subtracting(kept) {
            await disconnect(machine: machineID)
        }
    }

    /// Writes the changes not written yet and returns once the cache holds them: the app calls it
    /// before it quits.
    public func flushCache() async {
        await writeCache()?.value
    }

    /// Empties the cache, and erases the assets of the cards kept on the disk. The store keeps what
    /// it shows; the cache holds a machine again from its next reload, and a card fetches its assets
    /// again.
    public func wipeCache() async {
        await assets?.wipe()
        guard let cache else { return }
        cacheTask?.cancel()
        cacheTask = nil
        cacheDirt = CacheDirt()
        let previous = lastCacheWrite
        let wipe = Task.detached(priority: .utility) {
            await previous?.value
            try? await cache.wipe()
        }
        lastCacheWrite = wipe
        await wipe.value
    }

    /// Records the identity the service of machineID gave itself. Another service than the one the
    /// store holds the sessions of never saw them: they are forgotten, with the cursor.
    func noteIdentity(_ identity: String, of machineID: String) {
        let known = identities[machineID] ?? ""
        identities[machineID] = identity
        guard known != identity else { return }
        if !known.isEmpty {
            for (sessionID, owner) in machineOfSession where owner == machineID {
                forget(sessionID)
            }
            cursors[machineID] = nil
            projectsByMachine[machineID] = nil
            markReplaced(machineID)
            forgetAssets(of: machineID)
        }
        markCache(machineID) { $0.identity = true }
    }

    func markRemoved(_ sessionID: String) {
        guard let machineID = machineOfSession[sessionID] else { return }
        markCache(machineID) {
            $0.sessions.remove(sessionID)
            $0.items.remove(sessionID)
            $0.changedItems[sessionID] = nil
            $0.modules.remove(sessionID)
            $0.git.remove(sessionID)
            $0.removedSessions.insert(sessionID)
        }
    }

    func markReplaced(_ machineID: String) {
        markCache(machineID) { $0 = CacheDirt.Machine(replaces: true) }
    }

    func markForgotten(_ machineID: String) {
        guard cache != nil else { return }
        cacheDirt.machines[machineID] = nil
        cacheDirt.forgottenMachines.insert(machineID)
        scheduleCacheWrite()
    }

    func markCache(_ machineID: String, _ mark: (inout CacheDirt.Machine) -> Void) {
        guard cache != nil else { return }
        mark(&cacheDirt.machines[machineID, default: CacheDirt.Machine()])
        scheduleCacheWrite()
    }

    func markItems(of sessionID: String) {
        guard let machineID = machineOfSession[sessionID] else { return }
        markCache(machineID) { $0.items.insert(sessionID) }
    }

    /// The list of a session the cache holds the latest page of: the items of its own agent when
    /// they are loaded, the chat of the session reading those, every item otherwise. The pages of
    /// the sub-agents are read again when they open.
    func cachedList(of sessionID: String) -> ItemList? {
        let main = ItemList(sessionID: sessionID, scope: .main)
        if itemLists[main] != nil { return main }
        let all = ItemList(sessionID: sessionID, scope: .all)
        return itemLists[all] != nil ? all : nil
    }

    func markItem(_ item: Hubloo_V1_Item) {
        guard let machineID = machineOfSession[item.sessionID] else { return }
        markCache(machineID) { $0.changedItems[item.sessionID, default: []].insert(item.id) }
    }

    private func scheduleCacheWrite() {
        guard cacheTask == nil else { return }
        let sleep = sleep
        let interval = cacheInterval
        cacheTask = Task { [weak self] in
            do { try await sleep(interval) } catch { return }
            self?.writeCache()
        }
    }

    /// Hands what changed to the cache, after the writes before it; returns the write.
    @discardableResult
    func writeCache() -> Task<Void, Never>? {
        cacheTask?.cancel()
        cacheTask = nil
        guard let cache else { return nil }
        let batch = makeCacheBatch()
        guard !batch.isEmpty else { return lastCacheWrite }
        let previous = lastCacheWrite
        let write = Task.detached(priority: .utility) {
            await previous?.value
            do {
                try await cache.write(batch)
            } catch {
                // A batch lost leaves the cache behind the store: it starts over from empty.
                try? await cache.wipe()
            }
        }
        lastCacheWrite = write
        return write
    }

    /// The batch of what changed. The items of a list whose latest page is loading wait for it:
    /// a cache holding part of a page would hide the items before it. Its page held leaves the cache
    /// meanwhile, since the cursor of the batch may already count events the page lacks.
    private func makeCacheBatch() -> CacheBatch {
        var batch = CacheBatch(forgottenMachines: cacheDirt.forgottenMachines)
        var waiting = CacheDirt()
        for (machineID, dirt) in cacheDirt.machines {
            var changes = CacheBatch.MachineChanges(replaces: dirt.replaces)
            if dirt.replaces || dirt.identity { changes.identity = identities[machineID] ?? "" }
            if dirt.replaces || dirt.cursor { changes.cursor = cursors[machineID] ?? 0 }
            let owned = { (sessionID: String) in self.machineOfSession[sessionID] == machineID }
            let sessionIDs =
                dirt.replaces ? Set(machineOfSession.dictionary.filter { $0.value == machineID }.keys) : dirt.sessions
            changes.sessions = sessionIDs.filter(owned).compactMap { sessionsByID[$0] }
            if !dirt.replaces { changes.removedSessions = dirt.removedSessions }
            for sessionID in dirt.replaces ? sessionIDs : dirt.modules where owned(sessionID) {
                guard let modules = modulesBySession[sessionID] else { continue }
                changes.modules[sessionID] = Array(modules.values)
            }
            addGit(of: machineID, dirt: dirt, sessionIDs: sessionIDs, to: &changes)
            let whole = dirt.replaces ? sessionIDs : dirt.items
            let amended = dirt.replaces ? [:] : dirt.changedItems.filter { !whole.contains($0.key) }
            for sessionID in whole.union(amended.keys) where owned(sessionID) {
                guard let list = cachedList(of: sessionID), let items = itemLists[list] else { continue }
                guard loadingLatest[list] == nil else {
                    changes.droppedPages.insert(sessionID)
                    waiting.machines[machineID, default: CacheDirt.Machine()].items.insert(sessionID)
                    continue
                }
                changes.itemPages[sessionID] = cachePage(of: list, items: items, changed: amended[sessionID])
            }
            batch.machines[machineID] = changes
        }
        cacheDirt = waiting
        if !waiting.isEmpty { scheduleCacheWrite() }
        return batch
    }

    /// Adds to changes the git states of the sessions and the projects of the machine that changed,
    /// all of them when the changes replace what the cache holds.
    private func addGit(
        of machineID: String, dirt: CacheDirt.Machine, sessionIDs: Set<String>,
        to changes: inout CacheBatch.MachineChanges
    ) {
        for sessionID in dirt.replaces ? sessionIDs : dirt.git where machineOfSession[sessionID] == machineID {
            guard let git = gitBySession[sessionID] else { continue }
            changes.gitStates[sessionID] = git
        }
        let projects = projectsByMachine[machineID] ?? [:]
        let projectIDs = dirt.replaces ? Set(projects.keys) : dirt.projects
        changes.projects = projectIDs.compactMap { projects[$0] }
    }

    /// The page of the latest items of a list: whole, or only the changed items in it.
    private func cachePage(of list: ItemList, items: [Hubloo_V1_Item], changed: Set<String>?) -> CacheBatch.ItemPage {
        let latest = items.suffix(Self.cachedItemsPerSession)
        return CacheBatch.ItemPage(
            replaces: changed == nil,
            items: changed.map { ids in latest.filter { ids.contains($0.id) } } ?? Array(latest),
            oldestPosition: latest.first?.position,
            hasOlder: listsWithOlderItems.contains(list) || items.count > latest.count,
            openedAt: openedAt[list.sessionID] ?? .distantPast, scope: list.scope)
    }
}
