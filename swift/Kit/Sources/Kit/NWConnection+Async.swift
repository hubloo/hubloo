import Foundation
import Network
import Synchronization

// The callbacks of NWConnection, as async calls. Cancelling the calling task cancels the connection
// and ends the call with a CancellationError right away: a connection cancelled before it started
// never calls back, so no call may wait for it.
extension NWConnection {
    /// Starts the connection and returns once it is ready, or throws why it is not.
    func ready() async throws {
        try await withCancellableCallback { (once: OnceContinuation<Void>) in
            stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.resume(with: .success(()))
                case .failed(let error), .waiting(let error):
                    once.resume(with: .failure(error))
                case .cancelled:
                    once.resume(with: .failure(CancellationError()))
                default:
                    break
                }
            }
            start(queue: .global())
        }
    }

    /// Writes data and returns once the connection has taken it.
    func write(_ data: Data) async throws {
        try await withCancellableCallback { (once: OnceContinuation<Void>) in
            send(
                content: data,
                completion: .contentProcessed { error in
                    once.resume(with: error.map { .failure($0) } ?? .success(()))
                })
        }
    }

    /// Writes data, the one write of a request on the connection, and returns once the connection has
    /// taken it, or throws as soon as the connection fails: a connection that fails holds the sends it
    /// has, as when a service breaks off a TLS handshake the client already took for done.
    func writeRequest(_ data: Data) async throws {
        try await withCancellableCallback { (once: OnceContinuation<Void>) in
            stateUpdateHandler = { state in
                if case .failed(let error) = state { once.resume(with: .failure(error)) }
            }
            if case .failed(let error) = state { return once.resume(with: .failure(error)) }
            send(
                content: data,
                completion: .contentProcessed { error in
                    once.resume(with: error.map { .failure($0) } ?? .success(()))
                })
        }
    }

    /// Reads what arrived, waiting for at least a byte, and whether the peer has closed after it.
    func readChunk() async throws -> (data: Data, isComplete: Bool) {
        try await withCancellableCallback { (once: OnceContinuation<(data: Data, isComplete: Bool)>) in
            receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { chunk, _, isComplete, error in
                once.resume(with: error.map { .failure($0) } ?? .success((chunk ?? Data(), isComplete)))
            }
        }
    }

    /// Reads everything until the peer closes.
    func readToEnd() async throws -> Data {
        var data = Data()
        while true {
            let (chunk, isComplete) = try await readChunk()
            data.append(chunk)
            if isComplete { return data }
        }
    }

    /// Runs body, which arranges for a callback to resume once, and waits for it; cancelling the task
    /// cancels the connection and throws a CancellationError without waiting for the callback.
    private func withCancellableCallback<Value: Sendable>(
        _ body: (OnceContinuation<Value>) -> Void
    ) async throws -> Value {
        try Task.checkCancellation()
        let once = OnceContinuation<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                once.attach(continuation)
                body(once)
            }
        } onCancel: {
            once.resume(with: .failure(CancellationError()))
            cancel()
        }
    }
}

/// OnceContinuation resumes a continuation exactly once, whichever of its callbacks comes first,
/// even one that comes before the continuation exists.
final class OnceContinuation<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, Error>?
        var early: Result<Value, Error>?
        var done = false
    }

    private let state = Mutex(State())

    /// Gives the continuation to resume; resumes it now if a result came first.
    func attach(_ continuation: CheckedContinuation<Value, Error>) {
        let early = state.withLock { state -> Result<Value, Error>? in
            guard let early = state.early else {
                state.continuation = continuation
                return nil
            }
            state.early = nil
            return early
        }
        if let early { continuation.resume(with: early) }
    }

    /// Resumes with result, unless something resumed already.
    func resume(with result: Result<Value, Error>) {
        let continuation = state.withLock { state -> CheckedContinuation<Value, Error>? in
            guard !state.done else { return nil }
            state.done = true
            guard let continuation = state.continuation else {
                state.early = result
                return nil
            }
            state.continuation = nil
            return continuation
        }
        continuation?.resume(with: result)
    }
}
