import Testing

@testable import Kit

@Suite struct GitHubLoginTests {
    @Test func connectsStoresTheTokenAndDisconnects() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.json(200, granted)],
            "/user": [.json(200, user), .json(200, user)],
        ])
        let login = GitHubLogin(flow: makeFlow(client), store: InMemoryTokenStore())
        #expect(try await login.account() == nil)

        #expect(try await login.connect(try await login.start()) == octocat)
        #expect(try await login.token() == "ghu_secret")
        #expect(try await login.account() == octocat)

        try await login.disconnect()
        #expect(try await login.token() == nil)
        #expect(try await login.account() == nil)
    }

    @Test func keepsTheTokenWhenTheAccountCannotBeRead() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.json(200, granted)],
            "/user": [.json(500, "{}"), .json(200, user)],
        ])
        let login = GitHubLogin(flow: makeFlow(client), store: InMemoryTokenStore())
        let challenge = try await login.start()
        await #expect(throws: GitHubAuthError.unexpectedStatus(500)) { try await login.connect(challenge) }
        #expect(try await login.token() == "ghu_secret")
        #expect(try await login.account() == octocat)
    }

    @Test func keepsNoTokenWhenTheUserRefuses() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.json(200, #"{"error":"access_denied"}"#)],
        ])
        let login = GitHubLogin(flow: makeFlow(client), store: InMemoryTokenStore())
        let challenge = try await login.start()
        await #expect(throws: GitHubAuthError.accessDenied) { try await login.connect(challenge) }
        #expect(try await login.token() == nil)
    }
}
