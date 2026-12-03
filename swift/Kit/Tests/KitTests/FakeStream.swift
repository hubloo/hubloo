import Foundation
import SwiftProtobuf
import Synchronization
import Testing

@testable import Kit

/// A stream connection the test scripts: it pushes the frames of the service and reads what the
/// client sent.
final class FakeStreamConnection: StreamConnection {
    private struct State {
        var incoming: [Data] = []
        var reader: CheckedContinuation<Data, Error>?
        var sent: [Hubloo_V1_ClientFrame] = []
        var closed = false
    }

    private let state = Mutex(State())

    var sent: [Hubloo_V1_ClientFrame] { state.withLock { $0.sent } }
    var closed: Bool { state.withLock { $0.closed } }

    /// The Subscribe frames the client sent.
    var subscriptions: [Int64] {
        sent.compactMap { if case .subscribe(let subscribe) = $0.frame { subscribe.after } else { nil } }
    }

    /// The nonces of the Pings the client sent.
    var pings: [Int64] {
        sent.compactMap { if case .ping(let ping) = $0.frame { ping.nonce } else { nil } }
    }

    /// The nonces of the Pings the client sent that ask for the fingerprint of the state.
    var fingerprintPings: [Int64] {
        sent.compactMap { if case .ping(let ping) = $0.frame, ping.fingerprint { ping.nonce } else { nil } }
    }

    /// Makes the service write frame.
    func push(_ frame: Hubloo_V1_ServerFrame.OneOf_Frame) {
        var message = Hubloo_V1_ServerFrame()
        message.frame = frame
        let data = (try? message.serializedData()) ?? Data()
        let reader = state.withLock { state -> CheckedContinuation<Data, Error>? in
            guard let reader = state.reader else {
                state.incoming.append(data)
                return nil
            }
            state.reader = nil
            return reader
        }
        reader?.resume(returning: data)
    }

    func send(_ message: Data) async throws {
        let frame = try Hubloo_V1_ClientFrame(serializedBytes: message)
        try state.withLock { state in
            guard !state.closed else { throw WebSocketError.closed(code: nil) }
            state.sent.append(frame)
        }
    }

    func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let ready = state.withLock { state -> Result<Data, Error>? in
                if !state.incoming.isEmpty { return .success(state.incoming.removeFirst()) }
                if state.closed { return .failure(WebSocketError.closed(code: nil)) }
                state.reader = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    func close() {
        let reader = state.withLock { state in
            state.closed = true
            state.incoming = []
            defer { state.reader = nil }
            return state.reader
        }
        reader?.resume(throwing: WebSocketError.closed(code: nil))
    }
}

/// A stream transport handing out the connections the test queued, failing when none is queued.
final class FakeStreamTransport: StreamTransport {
    private struct State {
        var queued: [FakeStreamConnection?] = []
        var failures: [any Error] = []
        var opened: [FakeStreamConnection] = []
        var attempts = 0
    }

    private let state = Mutex(State())

    /// The connections handed out so far.
    var opened: [FakeStreamConnection] { state.withLock { $0.opened } }
    /// How many times the client tried to connect.
    var attempts: Int { state.withLock { $0.attempts } }

    /// Queues a connection that says Hello first with cursor, and the machine identity when given,
    /// unless hello is false, and returns it.
    @discardableResult
    func queue(hello: Bool = true, cursor: Int64 = 1_000, identity: String? = nil) -> FakeStreamConnection {
        let connection = FakeStreamConnection()
        if hello {
            connection.push(
                .hello(
                    .with {
                        $0.cursor = cursor
                        if let identity { $0.machine = .with { $0.id = identity } }
                    }))
        }
        state.withLock { $0.queued.append(connection) }
        return connection
    }

    /// Queues a failed attempt, which throws error.
    func queueFailure(_ error: any Error = URLError(.cannotConnectToHost)) {
        state.withLock { state in
            state.queued.append(nil)
            state.failures.append(error)
        }
    }

    func connect() async throws -> any StreamConnection {
        let next = state.withLock { state -> Result<FakeStreamConnection, any Error> in
            state.attempts += 1
            guard !state.queued.isEmpty, let connection = state.queued.removeFirst() else {
                return .failure(state.failures.isEmpty ? URLError(.cannotConnectToHost) : state.failures.removeFirst())
            }
            return .success(connection)
        }
        let connection = try next.get()
        state.withLock { $0.opened.append(connection) }
        return connection
    }
}

/// A clock the test moves by hand: every sleep waits until the test fires it.
final class ManualSleeper: Sendable {
    private struct Sleeper {
        let id: Int
        let duration: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    private struct State {
        var sleepers: [Sleeper] = []
        var next = 0
        var requested: [Duration] = []
    }

    private let state = Mutex(State())

    /// Every duration slept so far, fired or not.
    var requested: [Duration] { state.withLock { $0.requested } }
    /// The durations of the sleeps waiting.
    var pending: [Duration] { state.withLock { $0.sleepers.map(\.duration) } }

    var sleep: MachineConnection.Sleep {
        { [self] duration in try await self.wait(duration) }
    }

    private func wait(_ duration: Duration) async throws {
        let id = state.withLock { state in
            defer { state.next += 1 }
            return state.next
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let cancelled = state.withLock { state in
                    if Task.isCancelled { return true }
                    state.requested.append(duration)
                    state.sleepers.append(Sleeper(id: id, duration: duration, continuation: continuation))
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = state.withLock { state in
                state.sleepers.firstIndex { $0.id == id }.map { state.sleepers.remove(at: $0) }
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Ends the oldest sleep of duration, once one waits.
    func fire(_ duration: Duration, sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("a sleep of \(duration)", sourceLocation: sourceLocation) {
            self.pending.contains(duration)
        }
        let sleeper = state.withLock { state in
            state.sleepers.firstIndex { $0.duration == duration }.map { state.sleepers.remove(at: $0) }
        }
        sleeper?.continuation.resume()
    }
}

/// Collects the updates of a connection.
actor UpdateRecorder {
    private(set) var updates: [SyncUpdate] = []

    func record(_ update: SyncUpdate) {
        updates.append(update)
    }

    var states: [ConnectionState] {
        updates.compactMap { if case .state(let state) = $0 { state } else { nil } }
    }

    var events: [Int64] {
        updates.compactMap { if case .event(let event) = $0 { event.seq } else { nil } }
    }

    var reloads: [Int64] {
        updates.compactMap { if case .reload(_, let cursor) = $0 { cursor } else { nil } }
    }

    var failures: [ConnectionFailure] {
        updates.compactMap { if case .failure(let failure) = $0 { failure } else { nil } }
    }
}

/// An event of sequence seq changing a session.
func event(_ seq: Int64, session id: String = "ses_1") -> Hubloo_V1_ServerFrame.OneOf_Frame {
    .event(
        .with {
            $0.seq = seq
            $0.session = .with { $0.id = id }
        })
}
