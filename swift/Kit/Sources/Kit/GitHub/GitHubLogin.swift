import Foundation

/// GitHubLogin connects the app to GitHub with a device flow. It keeps the token in a SecretStore and
/// the login of the account in the settings.
public struct GitHubLogin: Sendable {
    /// The device flow that asks GitHub for the token and reads the account.
    public let flow: GitHubDeviceFlow
    /// Where the token is kept between launches.
    public let secrets: any SecretStore
    /// Where the login of the connected account is kept.
    public let settings: any SettingsStore

    /// Creates a login that runs flow, keeps the token in secrets and the login in settings.
    public init(flow: GitHubDeviceFlow, secrets: any SecretStore, settings: any SettingsStore) {
        self.flow = flow
        self.secrets = secrets
        self.settings = settings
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
        try await secrets.setSecret(token.value, for: .gitHubToken)
        return try await read(token: token.value)
    }

    /// Returns the stored token, or nil when the app is not connected.
    public func token() async throws -> String? {
        try await secrets.secret(.gitHubToken)
    }

    /// Reads the account of the stored token, or nil when the app is not connected.
    public func account() async throws -> GitHubAccount? {
        guard let token = try await token() else { return nil }
        return try await read(token: token)
    }

    /// Records the account of a token the iCloud Keychain brought from another device, when the
    /// settings name none yet, so the app shows as connected without asking to log in again. It
    /// returns that account, nil when there is no such token or the settings already name an account.
    @discardableResult
    public func restore() async throws -> GitHubAccount? {
        guard settings.settings.integrations.gitHubLogin == nil, let token = try await token() else { return nil }
        let account = try await flow.account(token: token)
        // A disconnect while the account was read forgot the token: recording the login would show
        // as connected an account the app holds no token of.
        guard try await self.token() == token else { return nil }
        var recorded = false
        try settings.update {
            guard $0.integrations.gitHubLogin == nil else { return }
            $0.integrations.gitHubLogin = account.login
            recorded = true
        }
        guard recorded else { return nil }
        // A disconnect between the check and the update forgot the token after it: the login goes
        // with it.
        guard try await self.token() == token else {
            try settings.update {
                if $0.integrations.gitHubLogin == account.login { $0.integrations.gitHubLogin = nil }
            }
            return nil
        }
        return account
    }

    /// Forgets the login, then the token; when the token cannot be forgotten, the login comes back, so
    /// the app never shows as disconnected an account it still holds the token of. The token is an
    /// item of the iCloud Keychain, so forgetting it disconnects the other devices of the user too. The grant itself
    /// stays on GitHub: the user revokes it from the settings of their account (Settings ›
    /// Applications › Authorized OAuth Apps), which invalidates the token everywhere it was copied.
    public func disconnect() async throws {
        let login = settings.settings.integrations.gitHubLogin
        try settings.update { $0.integrations.gitHubLogin = nil }
        do {
            try await secrets.setSecret(nil, for: .gitHubToken)
        } catch {
            _ = try? settings.update { $0.integrations.gitHubLogin = login }
            throw error
        }
    }

    private func read(token: String) async throws -> GitHubAccount {
        let account = try await flow.account(token: token)
        try settings.update { $0.integrations.gitHubLogin = account.login }
        return account
    }
}
