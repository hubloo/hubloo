import Foundation
import Kit
import Observation

/// ManualOrdering keeps the order the user gave by dragging, so a list never moves by itself: an
/// item keeps its place whatever happens to it, and a new item comes on top, the newest first, until
/// the user drags something.
public enum ManualOrdering {
    /// ordered lays out items in the manual order: first the items order does not know, the most
    /// recently created first, then the others in the order of order.
    public static func ordered<Item>(
        _ items: [Item], order: [String], id: (Item) -> String, created: (Item) -> Date
    ) -> [Item] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let (known, unknown) = items.reduce(into: ([Item](), [Item]())) { parts, item in
            if rank[id(item)] != nil { parts.0.append(item) } else { parts.1.append(item) }
        }
        let newest = unknown.sorted { lhs, rhs in
            let left = created(lhs)
            let right = created(rhs)
            return left != right ? left > right : id(lhs) < id(rhs)
        }
        return newest + known.sorted { (rank[id($0)] ?? 0) < (rank[id($1)] ?? 0) }
    }

    /// moving returns the order once the items at offsets of displayed move before destination, as
    /// a drag and drop gives them. The ids of order that displayed lacks, those of a machine offline,
    /// keep their place after the displayed ones.
    public static func moving(
        _ displayed: [String], fromOffsets offsets: IndexSet, toOffset destination: Int, order: [String]
    ) -> [String] {
        moving(displayed, fromOffsets: offsets, toOffset: destination, order: order) { [$0] }
    }

    /// moving returns the order once the rows at offsets of displayed move before destination, each
    /// row standing for the ids members gives, which keep their order and move together: the
    /// sessions of a group of chats, say.
    public static func moving(
        _ displayed: [String], fromOffsets offsets: IndexSet, toOffset destination: Int, order: [String],
        members: (String) -> [String]
    ) -> [String] {
        var moved = displayed
        moved.move(fromOffsets: offsets, toOffset: destination)
        let ids = moved.flatMap(members)
        let shown = Set(ids)
        return ids + order.filter { !shown.contains($0) }
    }
}

/// ManualOrderKeeper drops a session from the manual order once the store sees it archived, by the
/// app or by anyone else, so a session that comes back, relaunched, comes on top as a new one.
@MainActor
public enum ManualOrderKeeper {
    /// archivedInOrder are the sessions of order that session(_:) gives as archived.
    public static func archivedInOrder(_ order: [String], session: (String) -> Hubloo_V1_Session?) -> Set<String> {
        Set(order.filter { session($0)?.archived == true })
    }

    /// Lookup is what the keeper reads of the order: its sessions the store holds as archived, those
    /// it does not hold, and whether a machine is there to ask.
    struct Lookup: Sendable, Equatable {
        var archived: Set<String>
        var unknown: [String]
        var canAsk: Bool
    }

    /// run keeps the manual order of settings free of the archived sessions, until the task that
    /// runs it is cancelled: whether the store learns it from an event or a reload, or the order
    /// gains it from another device. The store loads the archived sessions only on demand: once a
    /// machine is live, or once canAsk says so, the sessions of the order it does not hold are asked
    /// for, once each, and those archived are dropped as they come. It looks up the sessions of the order alone, never
    /// the thousands the store may hold. The reads are its child tasks, cancelled with it.
    public static func run(
        store: Store, settings: SettingsModel, canAsk: (@MainActor () -> Bool)? = nil,
        retryDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(30)]
    ) async {
        let lookups = Observations {
            let order = settings.settings.order.sessions
            return Lookup(
                archived: archivedInOrder(order, session: store.session),
                unknown: order.filter { store.session($0) == nil },
                canAsk: canAsk?() ?? store.connectionStates.values.contains(.live))
        }
        await withTaskGroup(of: Void.self) { reads in
            var asked: Set<String> = []
            for await lookup in lookups {
                if !lookup.archived.isEmpty {
                    try? settings.update { $0.order.sessions.removeAll { lookup.archived.contains($0) } }
                }
                guard lookup.canAsk else { continue }
                for sessionID in lookup.unknown where asked.insert(sessionID).inserted {
                    reads.addTask { await read(sessionID, from: store, retryDelays: retryDelays) }
                }
            }
            reads.cancelAll()
        }
    }

    /// read asks the store for the session sessionID, and again after each of retryDelays while it
    /// fails for another reason than a session no machine has, until the task is cancelled.
    static func read(_ sessionID: String, from store: Store, retryDelays: [Duration]) async {
        for delay in [Duration.zero] + retryDelays {
            if delay > .zero, (try? await Task.sleep(for: delay)) == nil { return }
            do {
                try await store.fetchSession(sessionID)
                return
            } catch {
                if (error as? APIError)?.code == Store.sessionNotFoundCode || Task.isCancelled { return }
            }
        }
    }
}

extension Array {
    /// move moves the elements at offsets before the element at destination, as List.onMove does.
    mutating func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let moving = offsets.filter { $0 < count }.map { self[$0] }
        let before = offsets.filter { $0 < destination }.count
        for offset in offsets.sorted(by: >) where offset < count {
            remove(at: offset)
        }
        insert(contentsOf: moving, at: Swift.min(Swift.max(destination - before, 0), count))
    }
}
