import Foundation
import SwiftProtobuf
import Testing

@testable import Kit

private func liveSession(_ id: String, isLive: Bool = true) -> Hubloo_V1_Session {
    var live = session(id)
    live.isLive = isLive
    return live
}

private func refusal(code: String) throws -> HTTPResponse {
    let envelope = Hubloo_V1_Error.with { $0.code = code }
    return HTTPResponse(status: 409, headers: [:], body: try envelope.serializedData())
}

extension StoreTests {
    @Test func keepsWhatTheReadsSayOfTheLiveSessions() async {
        let store = await storeWithSession()

        store.apply(
            .reload(sessions: [liveSession("ses_1"), liveSession("ses_2", isLive: false)], cursor: 4), from: "m1")
        #expect(store.isLive("ses_1"))
        #expect(!store.isLive("ses_2"))

        store.apply(sessionEvent(5, session("ses_1")), from: "m1")
        #expect(store.isLive("ses_1"))

        store.apply(.reload(sessions: [liveSession("ses_1", isLive: false)], cursor: 6), from: "m1")
        #expect(!store.isLive("ses_1"))
        await store.disconnect(machine: "m1")
    }

    @Test func takesOnlyTheLivenessOfASessionReadAgain() async throws {
        let store = await storeWithSession()
        var read = liveSession("ses_1")
        read.title = "Read again"
        http.on("GET", "/v1/sessions/ses_1", answer: Hubloo_V1_GetSessionResponse.with { $0.session = read })

        try await store.refreshSession("ses_1")

        #expect(store.isLive("ses_1"))
        #expect(store.session("ses_1")?.title == session("ses_1").title)
        await store.disconnect(machine: "m1")
        #expect(!store.isLive("ses_1"))
    }

    @Test func marksLiveASessionWhoseMessageIsRefusedAsLive() async {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages") { _ in try refusal(code: Store.sessionLiveCode) }

        await #expect(throws: APIError.self) { try await store.sendMessage("ses_1", text: "hi") }

        #expect(store.isLive("ses_1"))
        #expect(store.pendingMessages(for: "ses_1").isEmpty)
        await store.disconnect(machine: "m1")
    }

    @Test func doesNotMarkLiveASessionRefusedForAnotherReason() async {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages") { _ in try refusal(code: "FAILED_PRECONDITION") }

        await #expect(throws: APIError.self) { try await store.sendMessage("ses_1", text: "hi") }

        #expect(!store.isLive("ses_1"))
        await store.disconnect(machine: "m1")
    }

    @Test func sendsTheSettingsThatRelaunchAnImportedSession() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())
        var settings = AppSettings()
        settings.sessions.model = "claude-opus-5-5"
        let snapshot = PreparedSnapshot(
            machineID: "m1",
            snapshot: SessionSettingsBuilder.build(from: settings, secrets: SessionSecrets(anthropicAPIKey: "sk-test")))

        try await store.sendMessage("ses_1", text: "again", now: false, snapshot: snapshot)
        await #expect(throws: StoreError.preparedForAnotherMachine("m1")) {
            try await store.sendMessage(
                "ses_1", text: "elsewhere", now: false,
                snapshot: PreparedSnapshot(machineID: "m2", snapshot: snapshot.snapshot))
        }
        try await store.sendMessage("ses_1", text: "plain")

        let sent = try http.requests.map { try Hubloo_V1_SendMessageRequest(serializedBytes: $0.body) }
        #expect(sent.map(\.hasSettings) == [true, false])
        #expect(sent.first?.settings.model == "claude-opus-5-5")
        await store.disconnect(machine: "m1")
    }

    @Test func readsALiveSessionAgainWhenAnImportRewritesIt() async {
        let store = await storeWithSession()
        store.apply(.reload(sessions: [liveSession("ses_1")], cursor: 4), from: "m1")
        http.on(
            "GET", "/v1/sessions/ses_1",
            answer: Hubloo_V1_GetSessionResponse.with { $0.session = liveSession("ses_1", isLive: false) })

        store.apply(
            .event(
                .with {
                    $0.seq = 5
                    $0.session = session("ses_1")
                    $0.itemsReset = true
                }), from: "m1")

        await eventually("the session read again") { !store.isLive("ses_1") }
        await store.disconnect(machine: "m1")
    }

    @Test func readsAnOpenSessionAgainWhenAnAppendSaysItsLivenessChanged() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([item("itm_1", at: 1)]))
        try await store.loadItems(for: "ses_1")
        http.on(
            "GET", "/v1/sessions/ses_1", answer: Hubloo_V1_GetSessionResponse.with { $0.session = liveSession("ses_1") }
        )
        var appended = liveSession("ses_1")
        appended.imported = true

        store.apply(sessionEvent(2, appended), from: "m1")
        await eventually("the session read again") { store.isLive("ses_1") }
        store.apply(sessionEvent(3, appended), from: "m1")
        var plain = session("ses_1")
        plain.isLive = true
        store.apply(sessionEvent(4, plain), from: "m1")

        #expect(http.requests.filter { $0.path == "/v1/sessions/ses_1" }.count == 1, "read once, while they disagree")
        await store.disconnect(machine: "m1")
    }
}
