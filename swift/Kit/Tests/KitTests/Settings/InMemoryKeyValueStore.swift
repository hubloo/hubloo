import Foundation
import Synchronization

@testable import Kit

/// InMemoryKeyValueStore is a KeyValueStore in memory that can play the changes of another device.
final class InMemoryKeyValueStore: KeyValueStore {
    private let values = Mutex<[String: Data]>([:])
    private let handlers = ExternalChangeHandlers()
    private let writes = Mutex<[String]>([])
    private let syncs = Mutex(0)
    private let syncing: Mutex<Bool>

    init(isSyncing: Bool = true) {
        syncing = Mutex(isSyncing)
    }

    /// writtenKeys are the keys set through set(_:forKey:), in order.
    var writtenKeys: [String] { writes.withLock { $0 } }
    var synchronizeCount: Int { syncs.withLock { $0 } }

    var isSyncing: Bool { syncing.withLock { $0 } }

    func data(forKey key: String) -> Data? { values.withLock { $0[key] } }

    func set(_ data: Data, forKey key: String) {
        values.withLock { $0[key] = data }
        writes.withLock { $0.append(key) }
    }

    func remove(forKey key: String) { _ = values.withLock { $0.removeValue(forKey: key) } }

    func synchronize() { syncs.withLock { $0 += 1 } }

    func onExternalChange(_ handler: @escaping @Sendable (KeyValueChange) -> Void) -> KeyValueObservation {
        handlers.add(handler)
    }

    /// receive stores values as another device would, then tells the observers with change.
    func receive(_ values: [String: Data], change: KeyValueChange? = nil) {
        self.values.withLock { $0.merge(values) { $1 } }
        handlers.notify(change ?? .keys(Set(values.keys)))
    }

    /// switchAccount replaces every value with those of another account, then tells the observers.
    func switchAccount(to values: [String: Data]) {
        self.values.withLock { $0 = values }
        handlers.notify(.all)
    }
}
