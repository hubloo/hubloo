import Foundation
import SwiftProtobuf
import Testing

@testable import Kit

/// A message of the user sent again after a failure: under the identifier it went under, which the
/// service takes once, and sent when the conversation holds it already.
extension StoreTests {
    private func message(_ clientMessageID: String, at position: Int64) -> Hubloo_V1_Item {
        .with {
            $0.id = "itm_\(position)"
            $0.sessionID = "ses_1"
            $0.position = position
            $0.userMessage = .with {
                $0.text = "hi"
                $0.clientMessageID = clientMessageID
            }
        }
    }

    @Test func sendsAMessageUnderTheIdentifierGiven() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())

        try await store.sendMessage("ses_1", text: "hi", now: false, snapshot: nil, clientMessageID: "cmsg_given")

        let sent = try http.requests.map { try Hubloo_V1_SendMessageRequest(serializedBytes: $0.body) }
        #expect(sent.map(\.clientMessageID) == ["cmsg_given"])
        await store.disconnect(machine: "m1")
    }

    /// The agent took a message whose send failed, as when its answer was too slow to come, and
    /// wrote on long before the user sends it again: it is in the conversation, far from its end, and
    /// goes nowhere, nor shows pending.
    @Test func aMessageSentAgainAfterItsSendFailedThatTheConversationHoldsGoesNowhere() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([]))
        try await store.loadItems(for: "ses_1", scope: .main)
        http.on("POST", "/v1/sessions/ses_1/messages") { _ in
            let envelope = Hubloo_V1_Error.with { $0.code = "EXECUTOR_UNAVAILABLE" }
            return HTTPResponse(status: 503, headers: [:], body: try envelope.serializedData())
        }
        await #expect(throws: APIError.self) {
            try await store.sendMessage("ses_1", text: "hi", now: false, snapshot: nil, clientMessageID: "cmsg_slow")
        }

        store.apply(message("cmsg_slow", at: 1))
        for position in 2...200 { store.apply(item("itm_\(position)", at: Int64(position), text: "suite")) }
        http.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())
        try await store.sendMessage("ses_1", text: "hi", now: false, snapshot: nil, clientMessageID: "cmsg_slow")

        #expect(http.requests.filter { $0.method == "POST" }.count == 1, "the agent took it: nothing goes again")
        #expect(store.pendingMessages(for: "ses_1").isEmpty, "the message shows in the conversation, not pending")
        await store.disconnect(machine: "m1")
    }

    @Test func aSessionForgottenForgetsTheMessagesWhoseSendFailed() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages") { _ in
            let envelope = Hubloo_V1_Error.with { $0.code = "EXECUTOR_UNAVAILABLE" }
            return HTTPResponse(status: 503, headers: [:], body: try envelope.serializedData())
        }
        await #expect(throws: APIError.self) {
            try await store.sendMessage("ses_1", text: "hi", now: false, snapshot: nil, clientMessageID: "cmsg_lost")
        }
        #expect(store.unsentMessages["ses_1"] == ["cmsg_lost"])

        store.forget("ses_1")

        #expect(store.unsentMessages["ses_1"] == nil)
        await store.disconnect(machine: "m1")
    }

    @Test func aMessageSentOnceItsSendFailedIsNoLongerUnsent() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages") { _ in
            let envelope = Hubloo_V1_Error.with { $0.code = "EXECUTOR_UNAVAILABLE" }
            return HTTPResponse(status: 503, headers: [:], body: try envelope.serializedData())
        }
        await #expect(throws: APIError.self) {
            try await store.sendMessage("ses_1", text: "hi", now: false, snapshot: nil, clientMessageID: "cmsg_again")
        }
        http.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())

        try await store.sendMessage("ses_1", text: "hi", now: false, snapshot: nil, clientMessageID: "cmsg_again")

        #expect(store.unsentMessages.isEmpty)
        await store.disconnect(machine: "m1")
    }

    @Test func aMessageSentForTheFirstTimeIsNotLookedFor() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([message("cmsg_reused", at: 1)]))
        try await store.loadItems(for: "ses_1", scope: .main)
        http.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())

        try await store.sendMessage("ses_1", text: "hi", now: false, snapshot: nil, clientMessageID: "cmsg_reused")

        #expect(http.requests.filter { $0.method == "POST" }.count == 1, "a send that never failed goes")
        await store.disconnect(machine: "m1")
    }

    @Test func aFailureAnsweredOnceTheMessageCameIsNoFailure() async throws {
        let store = await storeWithSession()
        // The item of the message the store sends next, as a service that kept it before its
        // answer brings it.
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([message("msg_1", at: 1)]))
        try await store.loadItems(for: "ses_1", scope: .main)
        http.on("POST", "/v1/sessions/ses_1/messages") { _ in
            let envelope = Hubloo_V1_Error.with { $0.code = "EXECUTOR_UNAVAILABLE" }
            return HTTPResponse(status: 503, headers: [:], body: try envelope.serializedData())
        }

        try await store.sendMessage("ses_1", text: "hi")

        #expect(store.pendingMessages(for: "ses_1").isEmpty)
        await store.disconnect(machine: "m1")
    }

    @Test func aMessageTheConversationDoesNotHoldFailsAsTheServiceAnswers() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/items", answer: page([message("cmsg_other", at: 1)]))
        try await store.loadItems(for: "ses_1", scope: .main)
        http.on("POST", "/v1/sessions/ses_1/messages") { _ in
            let envelope = Hubloo_V1_Error.with { $0.code = "EXECUTOR_UNAVAILABLE" }
            return HTTPResponse(status: 503, headers: [:], body: try envelope.serializedData())
        }

        await #expect(throws: APIError.self) {
            try await store.sendMessage("ses_1", text: "hi", now: false, snapshot: nil, clientMessageID: "cmsg_new")
        }
        #expect(store.pendingMessages(for: "ses_1").isEmpty)
        await store.disconnect(machine: "m1")
    }
}
