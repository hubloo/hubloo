import Testing

@testable import Kit

@Suite struct GitHubAppConfigurationTests {
    @Test func readsTheClientIDOfTheInfoPlist() {
        #expect(GitHubAppConfiguration.clientID(in: ["HublooGitHubClientID": " Iv23liHubloo\n"]) == "Iv23liHubloo")
    }

    @Test(
        arguments: [
            nil, [:], ["HublooGitHubClientID": ""], ["HublooGitHubClientID": "  "],
            ["HublooGitHubClientID": "$(HUBLOO_GITHUB_CLIENT_ID)"], ["HublooGitHubClientID": 42],
        ] as [[String: any Sendable]?])
    func hasNoClientIDWhenTheBuildSetNone(_ info: [String: any Sendable]?) {
        #expect(GitHubAppConfiguration.clientID(in: info) == nil)
    }
}
