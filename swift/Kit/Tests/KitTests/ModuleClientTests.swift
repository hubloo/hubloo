import Foundation
import Testing

@testable import Kit

/// A transport that keeps the requests it receives and answers each with the same response.
private final class RecordingTransport: Transport, @unchecked Sendable {
    let response: HTTPResponse
    private let lock = NSLock()
    private var recorded: [HTTPRequest] = []

    init(response: HTTPResponse) {
        self.response = response
    }

    var requests: [HTTPRequest] { lock.withLock { recorded } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { recorded.append(request) }
        return response
    }
}

@Suite struct ModuleClientTests {
    @Test func postsTheActionOnItsRoute() async throws {
        let transport = RecordingTransport(response: HTTPResponse(status: 200, headers: [:], body: Data()))
        try await ServiceClient(transport: transport).runModuleAction(
            sessionID: "ses_01", moduleID: "git", actionID: "push")

        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/v1/sessions/ses_01/modules/git/actions/push")
        #expect(request.headers["Content-Type"] == "application/x-protobuf")
        let body = try Hubloo_V1_RunModuleActionRequest(serializedBytes: request.body)
        #expect(body.sessionID == "ses_01")
        #expect(body.moduleID == "git")
        #expect(body.actionID == "push")
    }

    @Test func escapesEachSegment() async throws {
        let transport = RecordingTransport(response: HTTPResponse(status: 204, headers: [:], body: Data()))
        try await ServiceClient(transport: transport).runModuleAction(
            sessionID: "ses/01", moduleID: "my mod", actionID: "../x")
        #expect(transport.requests.first?.path == "/v1/sessions/ses%2F01/modules/my%20mod/actions/..%2Fx")
    }

    @Test func throwsTheErrorEnvelope() async throws {
        var envelope = Hubloo_V1_Error()
        envelope.code = "ACTION_NOT_FOUND"
        envelope.message = "no such action"
        let transport = RecordingTransport(
            response: HTTPResponse(status: 404, headers: [:], body: try envelope.serializedData()))
        await #expect(throws: APIError(status: 404, code: "ACTION_NOT_FOUND", message: "no such action")) {
            try await ServiceClient(transport: transport).runModuleAction(
                sessionID: "ses_01", moduleID: "git", actionID: "nope")
        }
    }
}
