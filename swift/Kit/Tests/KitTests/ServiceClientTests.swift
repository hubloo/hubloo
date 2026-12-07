import Foundation
import Testing

@testable import Kit

private struct FakeTransport: Transport {
    let expectedPath: String
    let response: HTTPResponse

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        #expect(request.path == expectedPath)
        return response
    }
}

@Suite struct ServiceClientTests {
    @Test func aFakeBuildsTheErrorTheAPIAnswers() {
        let error = APIError(status: 401, code: "UNAUTHENTICATED", message: "")

        #expect(error.status == 401)
        #expect(error.code == "UNAUTHENTICATED")
        #expect(error.message.isEmpty)
    }

    @Test func readsTheHealth() async throws {
        let body = Data(#"{"status":"ok","version":"1.2.3","commit":"abc"}"#.utf8)
        let transport = FakeTransport(
            expectedPath: "/v1/health", response: HTTPResponse(status: 200, headers: [:], body: body))
        #expect(
            try await ServiceClient(transport: transport).health()
                == Health(status: "ok", version: "1.2.3", commit: "abc"))
    }

    @Test func refusesAnotherHealthStatus() async {
        let transport = FakeTransport(
            expectedPath: "/v1/health", response: HTTPResponse(status: 503, headers: [:], body: Data()))
        await #expect(throws: HTTPError.unexpectedStatus(503)) {
            try await ServiceClient(transport: transport).health()
        }
    }

    @Test func readsTheMachineInProtobuf() async throws {
        var answer = Hubloo_V1_GetMachineResponse()
        answer.machine.id = "mch_01"
        answer.machine.name = "studio"
        let transport = FakeTransport(
            expectedPath: "/v1/machine",
            response: HTTPResponse(status: 200, headers: [:], body: try answer.serializedData()))
        let machine = try await ServiceClient(transport: transport).machine()
        #expect(machine.name == "studio")
        #expect(machine.id == "mch_01")
    }

    @Test func throwsTheErrorEnvelope() async throws {
        var envelope = Hubloo_V1_Error()
        envelope.code = "INTERNAL"
        envelope.message = "broken"
        let transport = FakeTransport(
            expectedPath: "/v1/machine",
            response: HTTPResponse(status: 500, headers: [:], body: try envelope.serializedData()))
        await #expect(throws: APIError(status: 500, code: "INTERNAL", message: "broken")) {
            try await ServiceClient(transport: transport).machine()
        }
    }

    @Test func callsAnErrorWithoutEnvelopeUnknown() async {
        let transport = FakeTransport(
            expectedPath: "/v1/machine", response: HTTPResponse(status: 502, headers: [:], body: Data()))
        await #expect(throws: APIError(status: 502, code: "UNKNOWN", message: "")) {
            try await ServiceClient(transport: transport).machine()
        }
    }

    @Test func localMachineUsesTheDataDirectory() {
        #expect(UnixSocketTransport.localMachine.path.hasSuffix("Application Support/Hubloo/hubloo.sock"))
    }

    @Test func localMachineIsTheSocketTheAppFollows() {
        #expect(
            UnixSocketTransport.localMachine(following: "/tmp/hvh/r.abc/data/hubloo.sock").path
                == "/tmp/hvh/r.abc/data/hubloo.sock")
        #expect(
            UnixSocketTransport.localMachine(following: nil).path.hasSuffix("Application Support/Hubloo/hubloo.sock"))
    }
}

@Suite(.timeLimit(.minutes(1))) struct TimeoutTests {
    @Test func aRequestTakesItsOwnTimeoutOverTheOneOfTheTransport() {
        #expect(HTTPRequest(method: "GET", path: "/v1/machine").timeout(or: .seconds(30)) == .seconds(30))
        #expect(
            HTTPRequest(method: "POST", path: "/v1/machine/tools/remember/join", timeout: .seconds(60))
                .timeout(or: .seconds(30)) == .seconds(60))
    }

    @Test func returnsWhatFinishesInTime() async throws {
        #expect(try await withTimeout(.seconds(30)) { 42 } == 42)
    }

    @Test func cancelsWhatTakesTooLong() async {
        await #expect(throws: TimeoutError()) {
            try await withTimeout(.milliseconds(5)) { try await Task.sleep(for: .seconds(30)) }
        }
    }

    @Test func passesTheErrorOfTheOperation() async {
        await #expect(throws: HTTPError.malformedResponse) {
            try await withTimeout(.seconds(30)) { throw HTTPError.malformedResponse }
        }
    }

    @Test func aCancelledRequestEndsRightAway() async {
        let transport = UnixSocketTransport(path: "/nonexistent/hubloo.sock")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await transport.send(HTTPRequest(method: "GET", path: "/v1/health"))
        }

        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
