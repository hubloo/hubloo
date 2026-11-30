import Foundation
import Testing

@testable import Kit

private struct FakeTransport: Transport {
    let response: HTTPResponse

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        #expect(request.path == "/v1/health")
        return response
    }
}

@Suite struct ServiceClientTests {
    @Test func readsTheHealth() async throws {
        let body = Data(#"{"status":"ok","version":"1.2.3","commit":"abc"}"#.utf8)
        let client = ServiceClient(
            transport: FakeTransport(response: HTTPResponse(status: 200, headers: [:], body: body)))
        #expect(try await client.health() == Health(status: "ok", version: "1.2.3", commit: "abc"))
    }

    @Test func refusesAnotherStatus() async {
        let client = ServiceClient(
            transport: FakeTransport(response: HTTPResponse(status: 503, headers: [:], body: Data())))
        await #expect(throws: HTTPError.unexpectedStatus(503)) { try await client.health() }
    }

    @Test func localMachineUsesTheDataDirectory() {
        #expect(UnixSocketTransport.localMachine.path.hasSuffix("Application Support/Hubloo/hubloo.sock"))
    }
}
