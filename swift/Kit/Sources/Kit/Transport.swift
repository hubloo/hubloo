import Foundation
import Network

/// How the app reaches a machine: a Unix socket today, the network later.
public protocol Transport: Sendable {
    /// Sends request and returns the answer.
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// The transport of the local machine: the Unix socket of its service.
public struct UnixSocketTransport: Transport {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    /// The socket of the service of this Mac, in its data directory.
    public static var localMachine: UnixSocketTransport {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return UnixSocketTransport(path: support.appending(path: "Hubloo/hubloo.sock").path(percentEncoded: false))
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let connection = NWConnection(to: .unix(path: path), using: .tcp)
        defer { connection.cancel() }
        try await connection.ready()
        try await connection.write(HTTPCodec.encode(request))
        return try HTTPCodec.decode(await connection.readToEnd())
    }
}
