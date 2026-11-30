import Foundation

/// GitHubLogin connects the app to GitHub with a device flow and keeps the token in a TokenStore.
public struct GitHubLogin: Sendable {
    /// The key of the GitHub token in the TokenStore.
    public static let tokenKey = "github"

    /// The device flow that asks GitHub for the token and reads the account.
    public let flow: GitHubDeviceFlow
    /// Where the token is kept between launches.
    public let store: any TokenStore

    /// Creates a login that runs flow and keeps the token in store.
    public init(flow: GitHubDeviceFlow, store: any TokenStore) {
        self.flow = flow
        self.store = store
    }

    /// Asks GitHub for the code to show to the user.
    public func start() async throws -> GitHubDeviceChallenge {
        try await flow.start()
    }

    /// Waits for the user to authorize challenge on GitHub, stores the token and returns the account.
    /// The token is stored before the account is read: GitHub does not issue it again, so when the
    /// read fails the app stays connected and ``account()`` can be retried.
    public func connect(_ challenge: GitHubDeviceChallenge) async throws -> GitHubAccount {
        let token = try await flow.authorize(challenge)
        try await store.setToken(token.value, for: Self.tokenKey)
        return try await flow.account(token: token.value)
    }

    /// Returns the stored token, or nil when the app is not connected.
    public func token() async throws -> String? {
        try await store.token(for: Self.tokenKey)
    }

    /// Reads the account of the stored token, or nil when the app is not connected.
    public func account() async throws -> GitHubAccount? {
        guard let token = try await token() else { return nil }
        return try await flow.account(token: token)
    }

    /// Forgets the token on this device. The grant itself stays on GitHub: the user revokes it from
    /// the settings of their account (Settings › Applications › Authorized GitHub Apps), which
    /// invalidates the token everywhere it was copied.
    public func disconnect() async throws {
        try await store.removeToken(for: Self.tokenKey)
    }
}
