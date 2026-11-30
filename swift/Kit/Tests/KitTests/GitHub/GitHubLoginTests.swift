import Security
import Testing

@testable import Kit

/// UndeletableSecretStore keeps its secrets and refuses to forget them.
private struct UndeletableSecretStore: SecretStore {
    let token: String

    func secret(_ key: SecretKey) async throws -> String? { key == .gitHubToken ? token : nil }

    func setSecret(_ value: String?, for key: SecretKey) async throws {
        guard value != nil else { throw SecretStoreError.keychain(errSecInteractionNotAllowed) }
    }
}

@Suite struct GitHubLoginTests {
    @Test func connectsStoresTheTokenAndDisconnects() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.json(200, granted)],
            "/user": [.json(200, user), .json(200, user)],
        ])
        let settings = KeyValueSettingsStore(store: InMemoryKeyValueStore())
        let login = GitHubLogin(flow: makeFlow(client), secrets: InMemorySecretStore(), settings: settings)
        #expect(try await login.account() == nil)

        #expect(try await login.connect(try await login.start()) == octocat)
        #expect(try await login.token() == "ghu_secret")
        #expect(settings.settings.integrations.gitHubLogin == "octocat")
        #expect(try await login.account() == octocat)

        try await login.disconnect()
        #expect(try await login.token() == nil)
        #expect(settings.settings.integrations.gitHubLogin == nil)
        #expect(try await login.account() == nil)
    }

    @Test func keepsTheTokenWhenTheAccountCannotBeRead() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.json(200, granted)],
            "/user": [.json(500, "{}"), .json(200, user)],
        ])
        let settings = KeyValueSettingsStore(store: InMemoryKeyValueStore())
        let login = GitHubLogin(flow: makeFlow(client), secrets: InMemorySecretStore(), settings: settings)
        let challenge = try await login.start()
        await #expect(throws: GitHubAuthError.unexpectedStatus(500)) { try await login.connect(challenge) }
        #expect(try await login.token() == "ghu_secret")
        #expect(settings.settings.integrations.gitHubLogin == nil)
        #expect(try await login.account() == octocat)
        #expect(settings.settings.integrations.gitHubLogin == "octocat")
    }

    @Test func keepsNoTokenWhenTheUserRefuses() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.json(200, #"{"error":"access_denied"}"#)],
        ])
        let settings = KeyValueSettingsStore(store: InMemoryKeyValueStore())
        let login = GitHubLogin(flow: makeFlow(client), secrets: InMemorySecretStore(), settings: settings)
        let challenge = try await login.start()
        await #expect(throws: GitHubAuthError.accessDenied) { try await login.connect(challenge) }
        #expect(try await login.token() == nil)
        #expect(settings.settings.integrations.gitHubLogin == nil)
    }

    @Test func keepsTheLoginWhenTheTokenCannotBeForgotten() async throws {
        let settings = KeyValueSettingsStore(store: InMemoryKeyValueStore())
        try settings.update { $0.integrations.gitHubLogin = "octocat" }
        let login = GitHubLogin(
            flow: makeFlow(FakeWebClient([:])), secrets: UndeletableSecretStore(token: "ghu_secret"),
            settings: settings)
        await #expect(throws: SecretStoreError.keychain(errSecInteractionNotAllowed)) { try await login.disconnect() }
        #expect(settings.settings.integrations.gitHubLogin == "octocat")
        #expect(try await login.token() == "ghu_secret")
    }
}
