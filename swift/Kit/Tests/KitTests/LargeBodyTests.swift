import Darwin
import Foundation
import Testing

@testable import Kit

/// A body too large to write at once goes over the socket piece by piece, and arrives whole.
@Suite struct LargeBodyTests {
    @Test(arguments: [
        0, 1, UnixSocketTransport.piece, UnixSocketTransport.piece + 1, UnixSocketTransport.piece * 3 + 17,
    ])
    func arrivesWhole(count: Int) async throws {
        let server = try OneRequestServer()
        defer { server.remove() }
        // Its bytes tell a piece out of its place; a slice keeps the indices of what it was cut from.
        let content = Data((0..<(count + 5)).map { UInt8(truncatingIfNeeded: $0 / 7 &+ $0 >> 11) }).dropFirst(5)
        async let received = server.body(of: count)

        let answer = try await UnixSocketTransport(path: server.path).send(
            HTTPRequest(method: "POST", path: "/v1/tasks/tsk_1/artefacts/file?name=a", body: content))

        #expect(answer.status == 200)
        #expect(try await received == Data(content))
    }
}

/// OneRequestServer answers one request on a Unix socket of its own, once it read its whole body.
private final class OneRequestServer: Sendable {
    let folder: String
    let path: String
    private let descriptor: Int32

    init() throws {
        var bytes = Array("/tmp/hublarge-XXXXXX".utf8CString)
        folder = String(cString: try #require(mkdtemp(&bytes)))
        path = folder + "/h.sock"
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in path.utf8.enumerated() { raw[index] = byte }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0 && listen(descriptor, 1) == 0)
    }

    func remove() {
        close(descriptor)
        try? FileManager.default.removeItem(atPath: folder)
    }

    /// The body of the request, count bytes long, read on a thread of its own.
    func body(of count: Int) async throws -> Data {
        let descriptor = descriptor
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                let connection = accept(descriptor, nil, nil)
                defer { close(connection) }
                var received = Data()
                var buffer = [UInt8](repeating: 0, count: 1 << 16)
                var bodyStart: Int?
                while bodyStart.map({ received.count - $0 < count }) ?? true {
                    let read = read(connection, &buffer, buffer.count)
                    guard read > 0 else { break }
                    received.append(contentsOf: buffer[0..<read])
                    bodyStart = bodyStart ?? received.range(of: Data("\r\n\r\n".utf8))?.upperBound
                }
                let answer = Array("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                _ = write(connection, answer, answer.count)
                continuation.resume(returning: received.dropFirst(bodyStart ?? received.count))
            }
        }
    }
}
