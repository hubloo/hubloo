import Foundation
import SwiftProtobuf
import Synchronization

@testable import Kit

/// A transport answering each request with a handler chosen by its method and path (without the
/// query), and recording the requests.
final class FakeHTTPTransport: Transport {
    typealias Handler = @Sendable (HTTPRequest) throws -> HTTPResponse

    private let state = Mutex<(handlers: [String: Handler], requests: [HTTPRequest])>(([:], []))

    /// The requests sent so far, in order.
    var requests: [HTTPRequest] { state.withLock { $0.requests } }

    /// Answers method on path with handler.
    func on(_ method: String, _ path: String, _ handler: @escaping Handler) {
        state.withLock { $0.handlers["\(method) \(path)"] = handler }
    }

    /// Answers method on path with message, in protobuf.
    func on(_ method: String, _ path: String, answer message: some SwiftProtobuf.Message) {
        let body = (try? message.serializedData()) ?? Data()
        on(method, path) { _ in HTTPResponse(status: 200, headers: [:], body: body) }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let route = "\(request.method) \(request.path.split(separator: "?", maxSplits: 1)[0])"
        let handler = state.withLock { state in
            state.requests.append(request)
            return state.handlers[route]
        }
        guard let handler else {
            var envelope = Hubloo_V1_Error()
            envelope.code = "NOT_FOUND"
            return HTTPResponse(status: 404, headers: [:], body: try envelope.serializedData())
        }
        return try handler(request)
    }
}
