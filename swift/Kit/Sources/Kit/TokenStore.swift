import Foundation
import Synchronization

/// TokenStore keeps the tokens of the outside services the user connected, under a key per service.
public protocol TokenStore: Sendable {
    /// Returns the token stored under key, or nil when there is none.
    func token(for key: String) async throws -> String?
    /// Stores token under key, replacing the previous one.
    func setToken(_ token: String, for key: String) async throws
    /// Forgets the token stored under key; forgetting a missing token is not an error.
    func removeToken(for key: String) async throws
}

/// InMemoryTokenStore is a TokenStore that forgets everything when the process ends, for tests and
/// previews.
public final class InMemoryTokenStore: TokenStore {
    private let tokens = Mutex<[String: String]>([:])

    /// Creates an empty store.
    public init() {}

    public func token(for key: String) async throws -> String? {
        tokens.withLock { $0[key] }
    }

    public func setToken(_ token: String, for key: String) async throws {
        tokens.withLock { $0[key] = token }
    }

    public func removeToken(for key: String) async throws {
        _ = tokens.withLock { $0.removeValue(forKey: key) }
    }
}
