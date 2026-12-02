import Foundation
import Kit
import Synchronization

/// MemoryKeyValueStore keeps the blobs of a KeyValueStore in memory, for the previews, the tests and
/// a scratch instance of the app.
public final class MemoryKeyValueStore: KeyValueStore {
    private let blobs = Mutex<[String: Data]>([:])

    /// MemoryKeyValueStore starts empty.
    public init() {}

    public var isSyncing: Bool { false }

    public func data(forKey key: String) -> Data? { blobs.withLock { $0[key] } }

    public func set(_ data: Data, forKey key: String) { blobs.withLock { $0[key] = data } }

    public func remove(forKey key: String) { _ = blobs.withLock { $0.removeValue(forKey: key) } }

    public func synchronize() {}

    public func onExternalChange(_ handler: @escaping @Sendable (KeyValueChange) -> Void) -> KeyValueObservation {
        KeyValueObservation {}
    }
}
