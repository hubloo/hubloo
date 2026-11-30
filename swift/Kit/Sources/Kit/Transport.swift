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
    /// How long a request may take, from connecting to the end of the answer.
    public let timeout: Duration

    public init(path: String, timeout: Duration = .seconds(30)) {
        self.path = path
        self.timeout = timeout
    }

    /// The socket of the service of this Mac, in its data directory.
    public static var localMachine: UnixSocketTransport {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return UnixSocketTransport(path: support.appending(path: "Hubloo/hubloo.sock").path(percentEncoded: false))
    }

    /// The reason the app refuses the socket, in words for the user; nil when it is the user's own,
    /// or missing.
    public var untrustedReason: String? {
        do {
            try SocketOwner.check(path)
            return nil
        } catch let error as UntrustedSocketError {
            return error.reason
        } catch {
            return nil
        }
    }

    /// Sends request; cancelling the task cancels the request, and a request past the timeout throws
    /// TimeoutError. A socket that is not the user's own throws UntrustedSocketError: the request
    /// may carry keys.
    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let path = path
        try SocketOwner.check(path)
        return try await withTimeout(timeout) {
            let connection = NWConnection(to: .unix(path: path), using: .tcp)
            defer { connection.cancel() }
            try await connection.ready()
            try await connection.write(HTTPCodec.encode(request))
            return try HTTPCodec.decode(await connection.readToEnd())
        }
    }
}
