import Foundation
import Testing

@testable import Kit

@Suite struct SessionClientTests {
    private let transport = FakeHTTPTransport()
    private var client: ServiceClient { ServiceClient(transport: transport) }

    private func session(_ id: String) -> Hubloo_V1_Session {
        var session = Hubloo_V1_Session()
        session.id = id
        return session
    }

    @Test func createsASessionWithTheIdentifierOfItsFirstMessage() async throws {
        var answer = Hubloo_V1_CreateSessionResponse()
        answer.session = session("ses_1")
        transport.on("POST", "/v1/sessions", answer: answer)
        var settings = Hubloo_V1_SessionSettings()
        settings.model = "opus"

        let created = try await client.createSession(
            cwd: "/src", settings: settings, text: "hello", clientMessageID: "msg_1")

        #expect(created.id == "ses_1")
        let request = try #require(transport.requests.first)
        #expect(request.headers["Content-Type"] == "application/x-protobuf")
        #expect(request.headers["Accept"] == "application/x-protobuf")
        let body = try Hubloo_V1_CreateSessionRequest(serializedBytes: request.body)
        #expect(body.cwd == "/src")
        #expect(body.text == "hello")
        #expect(body.clientMessageID == "msg_1")
        #expect(body.settings.model == "opus")
    }

    @Test func listsTheSessionsWithTheirCursor() async throws {
        var answer = Hubloo_V1_ListSessionsResponse()
        answer.sessions = [session("ses_1")]
        answer.cursor = 42
        transport.on("GET", "/v1/sessions", answer: answer)

        let listed = try await client.listSessions()
        _ = try await client.listSessions(includeArchived: true)

        #expect(listed.cursor == 42)
        #expect(listed.sessions.map(\.id) == ["ses_1"])
        #expect(transport.requests.map(\.path) == ["/v1/sessions", "/v1/sessions?include_archived=true"])
        #expect(transport.requests[0].body.isEmpty)
        #expect(transport.requests[0].headers["Content-Type"] == nil)
    }

    @Test func listsEverySessionPageAfterPageWithTheCursorOfTheFirst() async throws {
        transport.on("GET", "/v1/sessions") { request in
            var answer = Hubloo_V1_ListSessionsResponse()
            if request.path.contains("page_token=a%2Bb%3D") {
                answer.sessions = [session("ses_2")]
                answer.cursor = 50
            } else {
                answer.sessions = [session("ses_1")]
                answer.cursor = 42
                answer.nextPageToken = "a+b="
            }
            return HTTPResponse(status: 200, headers: [:], body: try answer.serializedData())
        }

        let listed = try await client.listAllSessions(includeArchived: true)

        #expect(listed.sessions.map(\.id) == ["ses_1", "ses_2"])
        #expect(listed.cursor == 42)
        #expect(listed.nextPageToken.isEmpty)
        #expect(
            transport.requests.map(\.path) == [
                "/v1/sessions?include_archived=true&page_size=500",
                "/v1/sessions?include_archived=true&page_size=500&page_token=a%2Bb%3D",
            ])
    }

    /// Answers the first page with ses_1 and token "next", and the page of "next" with sessions and
    /// nextToken.
    func answerPages(next sessions: [Hubloo_V1_Session], nextToken: String) {
        transport.on("GET", "/v1/sessions") { request in
            var answer = Hubloo_V1_ListSessionsResponse()
            let first = !request.path.contains("page_token")
            answer.sessions = first ? [session("ses_1")] : sessions
            answer.nextPageToken = first ? "next" : nextToken
            return HTTPResponse(status: 200, headers: [:], body: try answer.serializedData())
        }
    }

    @Test func stopsPagingOnATokenSeenBefore() async throws {
        answerPages(next: [session("ses_2")], nextToken: "next")

        let listed = try await client.listAllSessions()

        #expect(listed.sessions.map(\.id) == ["ses_1", "ses_2"])
        #expect(transport.requests.count == 2)
    }

    @Test func stopsPagingOnAnEmptyPage() async throws {
        answerPages(next: [], nextToken: "more")

        let listed = try await client.listAllSessions()

        #expect(listed.sessions.map(\.id) == ["ses_1"])
        #expect(transport.requests.count == 2)
    }

    @Test func getsASession() async throws {
        var answer = Hubloo_V1_GetSessionResponse()
        answer.session = session("ses_1")
        transport.on("GET", "/v1/sessions/ses_1", answer: answer)

        #expect(try await client.getSession("ses_1").id == "ses_1")
    }

    @Test func updatesOnlyWhatIsGiven() async throws {
        var answer = Hubloo_V1_UpdateSessionResponse()
        answer.session = session("ses_1")
        transport.on("PATCH", "/v1/sessions/ses_1", answer: answer)

        _ = try await client.updateSession("ses_1", model: "sonnet", commandID: "cmd_1")

        let body = try Hubloo_V1_UpdateSessionRequest(serializedBytes: try #require(transport.requests.first).body)
        #expect(body.sessionID == "ses_1")
        #expect(body.hasModel && body.model == "sonnet")
        #expect(!body.hasTitle && !body.hasEffort && !body.hasPermissionMode)
        #expect(body.commandID == "cmd_1")
    }

    @Test func sendsAMessageWithItsIdentifier() async throws {
        transport.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())

        try await client.sendMessage("ses_1", text: "go", clientMessageID: "msg_2", now: true)

        let body = try Hubloo_V1_SendMessageRequest(serializedBytes: try #require(transport.requests.first).body)
        #expect(body.sessionID == "ses_1")
        #expect(body.clientMessageID == "msg_2")
        #expect(body.text == "go")
        #expect(body.now)
        #expect(body.answersCardIds.isEmpty, "a message names no card unless told")
    }

    @Test func sendsTheCardsAMessageAnswers() async throws {
        transport.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())

        try await client.sendMessage(
            "ses_1", text: "not now", clientMessageID: "msg_3", answersCardIDs: ["crd_1", "crd_2"])

        let body = try Hubloo_V1_SendMessageRequest(serializedBytes: try #require(transport.requests.first).body)
        #expect(body.answersCardIds == ["crd_1", "crd_2"])
    }

    @Test func sendsTheImagesOfAMessageInTheirOrder() async throws {
        transport.on("POST", "/v1/sessions/ses_1/messages", answer: Hubloo_V1_SendMessageResponse())
        let images = [
            MessageImage(mediaType: "image/png", data: Data([1, 2, 3]), width: 3, height: 1, preview: Data([9])),
            MessageImage(mediaType: "image/jpeg", data: Data([4, 5]), width: 2, height: 1, preview: Data([8])),
        ]

        try await client.sendMessage("ses_1", text: "", images: images, clientMessageID: "msg_2")

        let body = try Hubloo_V1_SendMessageRequest(serializedBytes: try #require(transport.requests.first).body)
        #expect(body.text.isEmpty)
        #expect(body.images.map(\.mediaType) == ["image/png", "image/jpeg"])
        #expect(body.images.map(\.data) == [Data([1, 2, 3]), Data([4, 5])])
    }

    @Test func createsASessionWithTheImagesOfItsFirstMessage() async throws {
        var answer = Hubloo_V1_CreateSessionResponse()
        answer.session = session("ses_1")
        transport.on("POST", "/v1/sessions", answer: answer)
        let image = MessageImage(mediaType: "image/gif", data: Data([7]), width: 1, height: 1, preview: Data([6]))

        _ = try await client.createSession(
            cwd: "/src", settings: Hubloo_V1_SessionSettings(), text: "look", images: [image], clientMessageID: "msg_1")

        let body = try Hubloo_V1_CreateSessionRequest(serializedBytes: try #require(transport.requests.first).body)
        #expect(body.images.count == 1)
        #expect(body.images.first?.mediaType == "image/gif")
        #expect(body.images.first?.data == Data([7]))
    }

    @Test func answersAPermission() async throws {
        transport.on("POST", "/v1/sessions/ses_1/permissions/req_1", answer: Hubloo_V1_AnswerPermissionResponse())

        try await client.answerPermission("ses_1", requestID: "req_1", allow: false, message: "no", commandID: "cmd_1")

        let body = try Hubloo_V1_AnswerPermissionRequest(serializedBytes: try #require(transport.requests.first).body)
        #expect(body.requestID == "req_1")
        #expect(!body.allow)
        #expect(body.message == "no")
        #expect(body.commandID == "cmd_1")
    }

    @Test func answersTheQuestionsAndThePlansOfTheAgent() async throws {
        transport.on("POST", "/v1/sessions/ses_1/permissions/req_1", answer: Hubloo_V1_AnswerPermissionResponse())
        transport.on("POST", "/v1/sessions/ses_1/permissions/req_2", answer: Hubloo_V1_AnswerPermissionResponse())
        let answer = Hubloo_V1_QuestionAnswer.with {
            $0.question = "Which library?"
            $0.labels = ["luxon"]
            $0.text = "v3"
        }

        try await client.answerPermission(
            "ses_1", requestID: "req_1", allow: true, answers: [answer], commandID: "cmd_1")
        try await client.answerPermission(
            "ses_1", requestID: "req_2", allow: false, feedback: "Test it first.", commandID: "cmd_2")

        let answered = try Hubloo_V1_AnswerPermissionRequest(
            serializedBytes: try #require(transport.requests.first).body)
        #expect(answered.allow)
        #expect(answered.answers == [answer])
        #expect(answered.feedback.isEmpty)
        let sentBack = try Hubloo_V1_AnswerPermissionRequest(
            serializedBytes: try #require(transport.requests.last).body)
        #expect(!sentBack.allow)
        #expect(sentBack.answers.isEmpty)
        #expect(sentBack.feedback == "Test it first.")
    }

    @Test func postsTheCommandsWithTheirIdentifier() async throws {
        transport.on("POST", "/v1/sessions/ses_1/interrupt", answer: Hubloo_V1_InterruptSessionResponse())
        transport.on("POST", "/v1/sessions/ses_1/read", answer: Hubloo_V1_MarkReadResponse())
        transport.on("POST", "/v1/sessions/ses_1/archive", answer: Hubloo_V1_ArchiveSessionResponse())
        transport.on("POST", "/v1/sessions/ses_1/unarchive", answer: Hubloo_V1_UnarchiveSessionResponse())
        transport.on("POST", "/v1/sessions/ses_1/stop", answer: Hubloo_V1_StopSessionResponse())
        transport.on(
            "POST", "/v1/sessions/ses_1/complete",
            answer: Hubloo_V1_CompleteSessionResponse.with { $0.session = session("ses_1") })

        try await client.interrupt("ses_1", commandID: "cmd_1")
        try await client.markRead("ses_1", commandID: "cmd_2")
        try await client.archive("ses_1", commandID: "cmd_3")
        try await client.unarchive("ses_1", commandID: "cmd_4")
        try await client.stop("ses_1", commandID: "cmd_5")
        let completed = try await client.complete("ses_1", commandID: "cmd_6")

        #expect(completed.id == "ses_1")
        #expect(
            transport.requests.map(\.path) == [
                "/v1/sessions/ses_1/interrupt", "/v1/sessions/ses_1/read", "/v1/sessions/ses_1/archive",
                "/v1/sessions/ses_1/unarchive", "/v1/sessions/ses_1/stop", "/v1/sessions/ses_1/complete",
            ])
        #expect(transport.requests.allSatisfy { $0.method == "POST" })
        let bodies = transport.requests.map(\.body)
        let ids = [
            try Hubloo_V1_InterruptSessionRequest(serializedBytes: bodies[0]).commandID,
            try Hubloo_V1_MarkReadRequest(serializedBytes: bodies[1]).commandID,
            try Hubloo_V1_ArchiveSessionRequest(serializedBytes: bodies[2]).commandID,
            try Hubloo_V1_UnarchiveSessionRequest(serializedBytes: bodies[3]).commandID,
            try Hubloo_V1_StopSessionRequest(serializedBytes: bodies[4]).commandID,
            try Hubloo_V1_CompleteSessionRequest(serializedBytes: bodies[5]).commandID,
        ]
        #expect(ids == ["cmd_1", "cmd_2", "cmd_3", "cmd_4", "cmd_5", "cmd_6"])
    }

    @Test func saysWhetherTheAppShowsASession() async throws {
        transport.on("POST", "/v1/sessions/ses_1/view", answer: Hubloo_V1_ViewSessionResponse())

        try await client.viewSession("ses_1", viewed: true)
        try await client.viewSession("ses_1", viewed: false)

        let bodies = try transport.requests.map { try Hubloo_V1_ViewSessionRequest(serializedBytes: $0.body) }
        #expect(transport.requests.allSatisfy { $0.method == "POST" && $0.path == "/v1/sessions/ses_1/view" })
        #expect(bodies.map(\.sessionID) == ["ses_1", "ses_1"])
        #expect(bodies.map(\.viewed) == [true, false])
    }

    @Test func pagesTheItems() async throws {
        var answer = Hubloo_V1_ListItemsResponse()
        answer.hasMore_p = true
        transport.on("GET", "/v1/sessions/ses_1/items", answer: answer)

        let first = try await client.listItems("ses_1")
        _ = try await client.listItems("ses_1", before: 10, limit: 50)
        _ = try await client.listItems("ses_1", scope: .main)
        _ = try await client.listItems("ses_1", before: 10, scope: .agent("toolu_1&x=y"))

        #expect(first.hasMore_p)
        #expect(
            transport.requests.map(\.path) == [
                "/v1/sessions/ses_1/items", "/v1/sessions/ses_1/items?before=10&limit=50",
                "/v1/sessions/ses_1/items?agent_scope=AGENT_SCOPE_MAIN",
                "/v1/sessions/ses_1/items?before=10&agent_scope=AGENT_SCOPE_AGENT&agent_id=toolu_1%26x%3Dy",
            ])
    }

    @Test func escapesTheIdentifiersInThePath() {
        #expect(ServiceClient.sessionPath("a/b c", "items") == "/v1/sessions/a%2Fb%20c/items")
    }

    @Test func throwsTheErrorEnvelopeOfACommand() async throws {
        var envelope = Hubloo_V1_Error()
        envelope.code = "NOT_FOUND"
        envelope.message = "no session"
        let body = try envelope.serializedData()
        transport.on("POST", "/v1/sessions/ses_9/read") { _ in HTTPResponse(status: 404, headers: [:], body: body) }

        await #expect(throws: APIError(status: 404, code: "NOT_FOUND", message: "no session")) {
            try await client.markRead("ses_9", commandID: "cmd_1")
        }
    }
}

/// The cards the agent shows, and their assets.
extension SessionClientTests {
    @Test func answerCardPostsTheAnswer() async throws {
        transport.on("POST", "/v1/sessions/s/cards/c/answer", answer: Hubloo_V1_AnswerCardResponse())
        let answer = Hubloo_V1_CardAnswer.with {
            $0.text = "the second one"
            $0.comment = "typed in the composer"
        }

        try await client.answerCard("s", cardID: "c", answer: answer, commandID: "cmd_1")

        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/v1/sessions/s/cards/c/answer")
        #expect(request.headers["Content-Type"] == "application/x-protobuf")
        let body = try Hubloo_V1_AnswerCardRequest(serializedBytes: request.body)
        #expect(body.sessionID == "s")
        #expect(body.cardID == "c")
        #expect(body.answer == answer)
        #expect(!body.decline)
        #expect(body.commandID == "cmd_1")
    }

    @Test func declineCardPostsADeclineWithItsReason() async throws {
        transport.on("POST", "/v1/sessions/s/cards/c/answer", answer: Hubloo_V1_AnswerCardResponse())

        try await client.declineCard("s", cardID: "c", comment: "not now", commandID: "cmd_1")

        let body = try Hubloo_V1_AnswerCardRequest(serializedBytes: try #require(transport.requests.first).body)
        #expect(body.decline)
        #expect(body.answer.answer == nil)
        #expect(body.answer.comment == "not now")
        #expect(body.cardID == "c")
        #expect(body.commandID == "cmd_1")
    }

    @Test func actOnCardPostsTheAction() async throws {
        transport.on("POST", "/v1/sessions/s/cards/c/actions/a%20b", answer: Hubloo_V1_ActOnCardResponse())

        try await client.actOnCard("s", cardID: "c", actionID: "a b", commandID: "cmd_1")

        let request = try #require(transport.requests.first)
        #expect(request.path == "/v1/sessions/s/cards/c/actions/a%20b")
        let body = try Hubloo_V1_ActOnCardRequest(serializedBytes: request.body)
        #expect(body.sessionID == "s")
        #expect(body.cardID == "c")
        #expect(body.actionID == "a b")
        #expect(body.commandID == "cmd_1")
    }

    @Test func assetReturnsTheBytesAndTheirType() async throws {
        transport.on("GET", "/v1/sessions/s/assets/ast_1") { _ in
            HTTPResponse(status: 200, headers: ["content-type": "image/png"], body: Data([1, 2, 3]))
        }

        let asset = try await client.asset("s", assetID: "ast_1")

        #expect(asset.data == Data([1, 2, 3]))
        #expect(asset.mediaType == "image/png")
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET")
        #expect(request.body.isEmpty)
        #expect(request.headers["Accept"] == "application/x-protobuf", "an error comes back in protobuf")
    }

    @Test func assetThrowsTheErrorTheServiceAnswered() async throws {
        var envelope = Hubloo_V1_Error()
        envelope.code = "NOT_FOUND"
        envelope.message = "no asset"
        let body = try envelope.serializedData()
        transport.on("GET", "/v1/sessions/s/assets/ast_9") { _ in HTTPResponse(status: 404, headers: [:], body: body) }

        await #expect(throws: APIError(status: 404, code: "NOT_FOUND", message: "no asset")) {
            try await client.asset("s", assetID: "ast_9")
        }
    }
}
