import Foundation
import Testing

@testable import Kit

/// The socket of a running hubloo serve, given by HUBLOO_SOCKET; the suite is skipped without it.
private let socketPath = ProcessInfo.processInfo.environment["HUBLOO_SOCKET"]

@Suite(.enabled(if: socketPath != nil, "needs HUBLOO_SOCKET, the socket of a running hubloo serve"))
struct IntegrationTests {
    @Test func opensTheStreamOfTheService() async throws {
        let path = try #require(socketPath)
        let client = ServiceClient(transport: UnixSocketTransport(path: path))
        let machine = try await client.machine()

        let connection = try await UnixSocketStreamTransport(path: path).connect()
        defer { connection.close() }
        let frame = try Hubloo_V1_ServerFrame(serializedBytes: try await connection.receive())

        guard case .hello(let hello) = frame.frame else {
            Issue.record("the stream did not open with Hello")
            return
        }
        #expect(hello.machine.id == machine.id)
    }
}
