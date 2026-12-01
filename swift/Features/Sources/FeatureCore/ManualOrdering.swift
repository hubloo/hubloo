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
        var moved = displayed
        moved.move(fromOffsets: offsets, toOffset: destination)
        let shown = Set(displayed)
        return moved + order.filter { !shown.contains($0) }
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

    /// run keeps the manual order of settings free of the sessions store holds as archived, until the
    /// task that runs it is cancelled: whether the store learns it from an event, a reload or its
    /// cache, or the order gains it from another device. It looks up the sessions of the order alone,
    /// never the thousands the store may hold.
    public static func run(store: Store, settings: SettingsModel) async {
        let archived = Observations {
            archivedInOrder(settings.settings.order.sessions, session: store.session)
        }
        for await ids in archived where !ids.isEmpty {
            try? settings.update { $0.order.sessions.removeAll { ids.contains($0) } }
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
