import Foundation

/// A MemoryCache holds its content in memory, for the tests and the previews.
public actor MemoryCache: Cache {
    private struct Machine {
        var identity = ""
        var cursor: Int64 = 0
        var sessions: [String: Hubloo_V1_Session] = [:]
        var pages: [String: CacheBatch.ItemPage] = [:]
        var modules: [String: [Hubloo_V1_ModuleState]] = [:]
        var gitStates: [String: Hubloo_V1_GitState] = [:]
        var projects: [String: Hubloo_V1_Project] = [:]
    }

    private var machines: [String: Machine] = [:]

    /// The batches written so far, in order.
    public private(set) var batches: [CacheBatch] = []

    private let pageLimit: Int

    /// Creates an empty cache holding at most pageLimit pages of items.
    public init(pageLimit: Int = 20) {
        self.pageLimit = pageLimit
    }

    public func load() -> StoreSnapshot {
        var snapshot = StoreSnapshot()
        for (machineID, machine) in machines {
            snapshot.machines[machineID] = StoreSnapshot.MachineSnapshot(
                sessions: Array(machine.sessions.values), items: machine.pages.mapValues(\.items),
                sessionsWithOlderItems: Set(machine.pages.filter(\.value.hasOlder).keys), modules: machine.modules,
                cursor: machine.cursor, identity: machine.identity, openedAt: machine.pages.mapValues(\.openedAt),
                gitStates: machine.gitStates, projects: Array(machine.projects.values),
                itemScopes: machine.pages.mapValues(\.scope).filter { $0.value != .all })
        }
        return snapshot
    }

    public func write(_ batch: CacheBatch) {
        batches.append(batch)
        for machineID in batch.forgottenMachines {
            machines[machineID] = nil
        }
        for (machineID, changes) in batch.machines {
            if changes.replaces {
                machines[machineID] = Machine()
            }
            guard var machine = machines[machineID] else { continue }
            Self.apply(changes, to: &machine)
            machines[machineID] = machine
        }
        dropPagesOverLimit()
    }

    private static func apply(_ changes: CacheBatch.MachineChanges, to machine: inout Machine) {
        if let identity = changes.identity { machine.identity = identity }
        if let cursor = changes.cursor { machine.cursor = cursor }
        for sessionID in changes.removedSessions {
            machine.sessions[sessionID] = nil
            machine.pages[sessionID] = nil
            machine.modules[sessionID] = nil
            machine.gitStates[sessionID] = nil
        }
        for session in changes.sessions {
            machine.sessions[session.id] = session.cacheable
        }
        for sessionID in changes.droppedPages {
            machine.pages[sessionID] = nil
        }
        for (sessionID, page) in changes.itemPages where machine.sessions[sessionID] != nil {
            machine.pages[sessionID] = apply(page, to: machine.pages[sessionID])
        }
        for (sessionID, modules) in changes.modules where machine.sessions[sessionID] != nil {
            machine.modules[sessionID] = modules.isEmpty ? nil : modules
        }
        for (sessionID, git) in changes.gitStates where machine.sessions[sessionID] != nil {
            machine.gitStates[sessionID] = git
        }
        for project in changes.projects {
            machine.projects[project.id] = project
        }
    }

    /// The page held once page applies to held; nil when page amends a page not held, or held of
    /// another scope.
    private static func apply(_ page: CacheBatch.ItemPage, to held: CacheBatch.ItemPage?) -> CacheBatch.ItemPage? {
        var result: CacheBatch.ItemPage
        if page.replaces {
            result = page
        } else {
            guard var amended = held, amended.scope == page.scope else { return nil }
            for item in page.items {
                amended.items.removeAll { $0.id == item.id }
                amended.items.append(item)
            }
            if let oldest = page.oldestPosition { amended.items.removeAll { $0.position < oldest } }
            amended.hasOlder = page.hasOlder
            amended.openedAt = page.openedAt
            result = amended
        }
        result.items.sort { $0.position < $1.position }
        return result
    }

    /// Keeps the pages of the sessions opened most recently, across every machine.
    private func dropPagesOverLimit() {
        let pages = machines.flatMap { machineID, machine in
            machine.pages.map { (machineID: machineID, sessionID: $0.key, openedAt: $0.value.openedAt) }
        }
        let dropped = pages.sorted {
            ($0.openedAt, $0.machineID, $0.sessionID) > ($1.openedAt, $1.machineID, $1.sessionID)
        }
        .dropFirst(pageLimit)
        for page in dropped {
            machines[page.machineID]?.pages[page.sessionID] = nil
        }
    }

    public func wipe() {
        machines = [:]
    }
}
