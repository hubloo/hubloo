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

    @Test func localMachineUsesTheDataDirectory() {
        #expect(UnixSocketTransport.localMachine.path.hasSuffix("Application Support/Hubloo/hubloo.sock"))
    }
}
