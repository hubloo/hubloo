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

extension NWConnection {
    fileprivate func ready() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = Resumed()
            stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.claim() { continuation.resume() }
                case .failed(let error), .waiting(let error):
                    if resumed.claim() { continuation.resume(throwing: error) }
                case .cancelled:
                    if resumed.claim() { continuation.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            start(queue: .global())
        }
    }

    fileprivate func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            send(
                content: data,
                completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
        }
    }

    fileprivate func readToEnd() async throws -> Data {
        var data = Data()
        while true {
            let (chunk, isComplete): (Data?, Bool) = try await withCheckedThrowingContinuation { continuation in
                receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { chunk, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: (chunk, isComplete))
                    }
                }
            }
            if let chunk { data.append(chunk) }
            if isComplete { return data }
        }
    }
}

/// Lets exactly one of several callbacks resume a continuation.
private final class Resumed: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.withLock {
            defer { done = true }
            return !done
        }
    }
}
