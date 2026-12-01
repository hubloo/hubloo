import Foundation
import OSLog

/// A DeferredCache opens its cache in the background and passes every call on to it once open, so a
/// store can be made at once, before the keychain and the file of the cache answer. A cache that
/// cannot open, such as a keychain refusing an app signed without its entitlement, leaves a cache
/// that holds nothing and drops every write: the app then runs on what the services say alone.
public actor DeferredCache: Cache {
    private let opening: Task<(any Cache)?, Never>

    /// Starts opening the cache open returns.
    public init(_ open: @escaping @Sendable () async throws -> any Cache) {
        opening = Task.detached(priority: .userInitiated) {
            do {
                return try await open()
            } catch {
                Self.logger.warning(
                    "the cache cannot open, the app runs without it: \(String(describing: error), privacy: .public)")
                return nil
            }
        }
    }

    private static let logger = Logger(subsystem: "com.hubloo.kit", category: "cache")

    /// Whether the cache opened, once it tried.
    public var isOpen: Bool {
        get async { await opening.value != nil }
    }

    public func load() async -> StoreSnapshot {
        await opening.value?.load() ?? StoreSnapshot()
    }

    public func write(_ batch: CacheBatch) async throws {
        try await opening.value?.write(batch)
    }

    public func wipe() async throws {
        try await opening.value?.wipe()
    }
}
