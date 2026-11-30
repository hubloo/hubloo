import Foundation
import Testing

@testable import Kit

@MainActor @Suite struct CreateSessionSnapshotTests {
    @Test func sendsTheSnapshotOfTheSettings() async throws {
        let http = FakeHTTPTransport()
        http.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        let store = Store(makeID: { "msg_1" })
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        var settings = AppSettings()
        settings.sessions.model = "claude-opus-5-5"
        let snapshot = SessionSettingsBuilder.build(
            from: settings, secrets: SessionSecrets(anthropicAPIKey: "sk-test"))

        let id = try await store.createSession(on: "m1", cwd: "/src", snapshot: snapshot, text: "start")

        #expect(id == "ses_1")
        let body = try Hubloo_V1_CreateSessionRequest(serializedBytes: try #require(http.requests.last).body)
        #expect(body.settings.model == "claude-opus-5-5")
        #expect(body.settings.env[SessionSettingsBuilder.Variable.apiKey] == "sk-test")
        #expect(body.text == "start")
        await store.disconnect(machine: "m1")
    }
}
