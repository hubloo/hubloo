import Foundation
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

/// DisconnectingWebClient disconnects login while it answers the read of the account.
private final class DisconnectingWebClient: WebClient, @unchecked Sendable {
    var login: GitHubLogin?

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await login?.disconnect()
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(user.utf8), response)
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
        #expect(try await login.token() == "gho_secret")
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
        #expect(try await login.token() == "gho_secret")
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

    @Test func restoresTheAccountOfATokenSyncedFromAnotherDevice() async throws {
        let client = FakeWebClient(["/user": [.json(200, user)]])
        let settings = KeyValueSettingsStore(store: InMemoryKeyValueStore())
        let login = GitHubLogin(
            flow: makeFlow(client), secrets: InMemorySecretStore([.gitHubToken: "gho_secret"]), settings: settings)
        #expect(try await login.restore() == octocat)
        #expect(settings.settings.integrations.gitHubLogin == "octocat")
        #expect(try await login.restore() == nil)
        #expect(client.requests.count == 1)
    }

    @Test func restoresNothingWhenDisconnectedWhileTheAccountIsRead() async throws {
        let secrets = InMemorySecretStore([.gitHubToken: "gho_secret"])
        let client = DisconnectingWebClient()
        let settings = KeyValueSettingsStore(store: InMemoryKeyValueStore())
        let login = GitHubLogin(flow: makeFlow(FakeWebClient([:])), secrets: secrets, settings: settings)
        let racing = GitHubLogin(
            flow: GitHubDeviceFlow(clientID: "Ov23liHubloo", client: client), secrets: secrets, settings: settings)
        client.login = login
        #expect(try await racing.restore() == nil)
        #expect(settings.settings.integrations.gitHubLogin == nil)
        #expect(try await secrets.secret(.gitHubToken) == nil)
    }

    @Test func restoresNothingWithoutAToken() async throws {
        let client = FakeWebClient([:])
        let settings = KeyValueSettingsStore(store: InMemoryKeyValueStore())
        let login = GitHubLogin(flow: makeFlow(client), secrets: InMemorySecretStore(), settings: settings)
        #expect(try await login.restore() == nil)
        #expect(settings.settings.integrations.gitHubLogin == nil)
        #expect(client.requests.isEmpty)
    }

    @Test func keepsTheLoginWhenTheTokenCannotBeForgotten() async throws {
        let settings = KeyValueSettingsStore(store: InMemoryKeyValueStore())
        try settings.update { $0.integrations.gitHubLogin = "octocat" }
        let login = GitHubLogin(
            flow: makeFlow(FakeWebClient([:])), secrets: UndeletableSecretStore(token: "gho_secret"),
            settings: settings)
        await #expect(throws: SecretStoreError.keychain(errSecInteractionNotAllowed)) { try await login.disconnect() }
        #expect(settings.settings.integrations.gitHubLogin == "octocat")
        #expect(try await login.token() == "gho_secret")
    }
}
