import Foundation
import SwiftProtobuf
import Synchronization
import Testing

@testable import Kit

extension StoreTests {
    @Test func sendsTheCommandsToTheMachineOfTheSession() async throws {
        let other = FakeHTTPTransport()
        let store = await storeWithSession()
        await store.connect(machine: "m2", client: ServiceClient(transport: other), transport: FakeStreamTransport())
        store.apply(sessionEvent(1, session("ses_2")), from: "m2")
        for path in ["interrupt", "read", "archive", "unarchive", "stop", "complete", "permissions/req_1"] {
            other.on("POST", "/v1/sessions/ses_2/\(path)", answer: Hubloo_V1_MarkReadResponse())
        }
        other.on("PATCH", "/v1/sessions/ses_2", answer: Hubloo_V1_UpdateSessionResponse())

        try await store.interrupt("ses_2")
        try await store.markRead("ses_2")
        try await store.archive("ses_2")
        try await store.unarchive("ses_2")
        try await store.stop("ses_2")
        try await store.complete("ses_2")
        try await store.answerPermission("ses_2", requestID: "req_1", allow: true)
        try await store.updateSession("ses_2", title: "new")

        #expect(other.requests.count == 8)
        #expect(http.requests.isEmpty)
        #expect(store.session("ses_2")?.title == "")
        await #expect(throws: StoreError.unknownSession("ses_9")) { try await store.markRead("ses_9") }
        await store.disconnect(machine: "m1")
        await store.disconnect(machine: "m2")
    }

    @Test func duplicatesDeletesRewindsAndForksASession() async throws {
        let store = await storeWithSession()
        http.on(
            "POST", "/v1/sessions/ses_1/duplicate",
            answer: Hubloo_V1_DuplicateSessionResponse.with { $0.session = session("ses_dup") })
        http.on(
            "POST", "/v1/sessions/ses_1/fork",
            answer: Hubloo_V1_ForkSessionResponse.with { $0.session = session("ses_fork") })
        http.on(
            "POST", "/v1/sessions/ses_1/rewind",
            answer: Hubloo_V1_RewindSessionResponse.with { $0.dropped = [.with { $0.text = "plus tard" }] })
        http.on("POST", "/v1/sessions/ses_1/delete", answer: Hubloo_V1_DeleteSessionResponse())

        let duplicated = try await store.duplicate("ses_1")
        let forked = try await store.fork("ses_1", fromMessage: "msg_a")
        let dropped = try await store.rewind("ses_1", toMessage: "msg_b", mode: .conversation)
        try await store.delete("ses_1")

        #expect(duplicated == "ses_dup")
        #expect(forked == "ses_fork")
        #expect(dropped.map(\.text) == ["plus tard"], "the rewind gives back the queued messages it dropped")
        #expect(
            http.requests.map(\.path) == [
                "/v1/sessions/ses_1/duplicate", "/v1/sessions/ses_1/fork", "/v1/sessions/ses_1/rewind",
                "/v1/sessions/ses_1/delete",
            ])
        let bodies = http.requests.map(\.body)
        #expect(try Hubloo_V1_DuplicateSessionRequest(serializedBytes: bodies[0]).commandID == "msg_1")
        #expect(try Hubloo_V1_ForkSessionRequest(serializedBytes: bodies[1]).clientMessageID == "msg_a")
        let rewind = try Hubloo_V1_RewindSessionRequest(serializedBytes: bodies[2])
        #expect(rewind.clientMessageID == "msg_b")
        #expect(rewind.mode == .conversation)
        #expect(try Hubloo_V1_DeleteSessionRequest(serializedBytes: bodies[3]).commandID == "msg_1")
        #expect(store.session("ses_1") != nil, "the session leaves once its event arrives")
        await store.disconnect(machine: "m1")
    }

    @Test func sendsTheCardsAMessageAnswers() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())

        try await store.sendMessage(
            "ses_1", text: "not now", now: false, snapshot: nil, clientMessageID: "msg_7", answersCardIDs: ["crd_1"])
        try await store.sendMessage("ses_1", text: "and this", now: false, snapshot: nil, clientMessageID: "msg_8")

        let bodies = try http.requests.map { try Hubloo_V1_SendMessageRequest(serializedBytes: $0.body) }
        #expect(bodies.map(\.clientMessageID) == ["msg_7", "msg_8"])
        #expect(bodies.map(\.answersCardIds) == [["crd_1"], []], "a message names no card unless told")
        await store.disconnect(machine: "m1")
    }

    @Test func withdrawsAMessageFromTheQueueOfTheAgent() async throws {
        let store = await storeWithSession()
        http.on(
            "POST", "/v1/sessions/ses_1/messages/msg_a/withdraw",
            answer: Hubloo_V1_WithdrawMessageResponse.with { $0.withdrawn = true })
        http.on("POST", "/v1/sessions/ses_1/messages/msg_b/withdraw", answer: Hubloo_V1_WithdrawMessageResponse())

        let withdrawn = try await store.withdrawMessage("ses_1", clientMessageID: "msg_a")
        let taken = try await store.withdrawMessage("ses_1", clientMessageID: "msg_b")

        #expect(withdrawn)
        #expect(!taken, "the agent took it first")
        let sent = try Hubloo_V1_WithdrawMessageRequest(serializedBytes: try #require(http.requests.first).body)
        #expect(sent.clientMessageID == "msg_a")
        await #expect(throws: StoreError.unknownSession("ses_9")) {
            try await store.withdrawMessage("ses_9", clientMessageID: "msg_a")
        }
    }

    @Test func sendsAMessageWaitingInTheQueueNow() async throws {
        let store = await storeWithSession()
        http.on(
            "POST", "/v1/sessions/ses_1/messages/msg_a/send-now",
            answer: Hubloo_V1_SendMessageNowResponse.with { $0.sent = true })
        http.on("POST", "/v1/sessions/ses_1/messages/msg_b/send-now", answer: Hubloo_V1_SendMessageNowResponse())

        let sent = try await store.sendNow("ses_1", clientMessageID: "msg_a")
        let taken = try await store.sendNow("ses_1", clientMessageID: "msg_b")

        #expect(sent)
        #expect(!taken, "the agent took it first")
        let request = try Hubloo_V1_SendMessageNowRequest(serializedBytes: try #require(http.requests.first).body)
        #expect(request.clientMessageID == "msg_a")
        await #expect(throws: StoreError.unknownSession("ses_9")) {
            try await store.sendNow("ses_9", clientMessageID: "msg_a")
        }
    }

    @Test func aStopNamesTheMessagesWaitingInTheQueue() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/interrupt", answer: Hubloo_V1_InterruptSessionResponse())

        try await store.interrupt("ses_1", queued: ["msg_a", "msg_b"])

        let request = try Hubloo_V1_InterruptSessionRequest(serializedBytes: try #require(http.requests.first).body)
        #expect(request.queuedClientMessageIds == ["msg_a", "msg_b"])
        #expect(!request.commandID.isEmpty)
    }

    @Test func tellsTheMachineOfASessionWhetherTheAppShowsIt() async throws {
        let other = FakeHTTPTransport()
        let store = await storeWithSession()
        await store.connect(machine: "m2", client: ServiceClient(transport: other), transport: FakeStreamTransport())
        store.apply(sessionEvent(1, session("ses_2")), from: "m2")
        other.on("POST", "/v1/sessions/ses_2/view", answer: Hubloo_V1_ViewSessionResponse())

        try await store.viewSession("ses_2", viewed: true)
        try await store.viewSession("ses_2", viewed: false)

        let bodies = try other.requests.map { try Hubloo_V1_ViewSessionRequest(serializedBytes: $0.body) }
        #expect(bodies.map(\.viewed) == [true, false])
        #expect(http.requests.isEmpty)
        await #expect(throws: StoreError.unknownSession("ses_9")) { try await store.viewSession("ses_9", viewed: true) }
        await store.disconnect(machine: "m1")
        await store.disconnect(machine: "m2")
    }

    @Test func answersTheQuestionsAndThePlansOfTheAgent() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/permissions/req_1", answer: Hubloo_V1_AnswerPermissionResponse())
        http.on("POST", "/v1/sessions/ses_1/permissions/req_2", answer: Hubloo_V1_AnswerPermissionResponse())
        let answer = Hubloo_V1_QuestionAnswer.with {
            $0.question = "Which features?"
            $0.labels = ["Dark mode", "Offline"]
        }

        try await store.answerQuestions("ses_1", requestID: "req_1", answers: [answer])
        try await store.sendPlanBack("ses_1", requestID: "req_2", feedback: "Test it first.")

        let answered = try Hubloo_V1_AnswerPermissionRequest(serializedBytes: try #require(http.requests.first).body)
        #expect(answered.requestID == "req_1")
        #expect(answered.allow)
        #expect(!answered.always)
        #expect(answered.answers == [answer])
        let sentBack = try Hubloo_V1_AnswerPermissionRequest(serializedBytes: try #require(http.requests.last).body)
        #expect(sentBack.requestID == "req_2")
        #expect(!sentBack.allow)
        #expect(sentBack.feedback == "Test it first.")
        await store.disconnect(machine: "m1")
    }

    @Test func answersDeclinesAndActsOnACardOfTheSession() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/cards/crd_1/answer", answer: Hubloo_V1_AnswerCardResponse())
        http.on("POST", "/v1/sessions/ses_1/cards/crd_2/answer", answer: Hubloo_V1_AnswerCardResponse())
        http.on("POST", "/v1/sessions/ses_1/cards/crd_3/actions/deploy", answer: Hubloo_V1_ActOnCardResponse())
        let answer = Hubloo_V1_CardAnswer.with { $0.approval = Hubloo_V1_ApprovalAnswer() }

        try await store.answerCard("ses_1", cardID: "crd_1", answer: answer)
        try await store.declineCard("ses_1", cardID: "crd_2", comment: "not now")
        try await store.actOnCard("ses_1", cardID: "crd_3", actionID: "deploy")

        let bodies = http.requests.map(\.body)
        let answered = try Hubloo_V1_AnswerCardRequest(serializedBytes: bodies[0])
        #expect(answered.answer == answer)
        #expect(!answered.decline)
        #expect(answered.commandID == "msg_1")
        let declined = try Hubloo_V1_AnswerCardRequest(serializedBytes: bodies[1])
        #expect(declined.decline)
        #expect(declined.answer.comment == "not now")
        #expect(try Hubloo_V1_ActOnCardRequest(serializedBytes: bodies[2]).actionID == "deploy")
        await #expect(throws: StoreError.unknownSession("ses_9")) {
            try await store.answerCard("ses_9", cardID: "crd_1", answer: answer)
        }
        await store.disconnect(machine: "m1")
    }

    @Test func sendsACommandAgainUnderTheSameIdentifierWhenItsAnswerIsLost() async throws {
        let ids = Mutex(0)
        let slept = Mutex<[Duration]>([])
        let store = Store(
            // The waits of the retries pass at once; those of the stream, which never opens, never end.
            sleep: { duration in
                guard [.milliseconds(250), .milliseconds(500)].contains(duration) else {
                    try await Task.sleep(for: .seconds(3600))
                    return
                }
                slept.withLock { $0.append(duration) }
            },
            makeID: {
                ids.withLock {
                    $0 += 1; return "cmd_\($0)"
                }
            })
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        store.apply(sessionEvent(1, session("ses_1")), from: "m1")
        let attempts = Mutex(0)
        http.on("POST", "/v1/sessions/ses_1/interrupt") { _ in
            guard
                attempts.withLock({
                    $0 += 1; return $0
                }) > 2
            else { throw URLError(.networkConnectionLost) }
            return HTTPResponse(status: 200, headers: [:], body: Data())
        }
        http.on("POST", "/v1/sessions/ses_1/stop") { _ in throw URLError(.timedOut) }

        try await store.interrupt("ses_1")
        await #expect(throws: URLError.self) { try await store.stop("ses_1") }
        await #expect(throws: APIError.self) { try await store.archive("ses_1") }

        let sent = try http.requests.map {
            ($0.path, try Hubloo_V1_InterruptSessionRequest(serializedBytes: $0.body).commandID)
        }
        #expect(
            sent.map(\.0) == Array(repeating: "/v1/sessions/ses_1/interrupt", count: 3)
                + Array(repeating: "/v1/sessions/ses_1/stop", count: 3) + ["/v1/sessions/ses_1/archive"])
        #expect(sent.map(\.1) == ["cmd_1", "cmd_1", "cmd_1", "cmd_2", "cmd_2", "cmd_2", "cmd_3"])
        #expect(
            slept.withLock { $0 } == [.milliseconds(250), .milliseconds(500), .milliseconds(250), .milliseconds(500)])
        await store.disconnect(machine: "m1")
    }
}
