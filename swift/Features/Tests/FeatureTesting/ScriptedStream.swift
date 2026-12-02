import Foundation
import Kit
import Synchronization

/// ScriptedStreamTransport opens one stream that says Hello, then carries the frames the test
/// pushes: the live text of an agent reaches the Store through the whole path of the app, its
/// decoding and its batching included.
public final class ScriptedStreamTransport: StreamTransport {
    /// The stream the store reads.
    public let connection = ScriptedStreamConnection()

    /// A transport whose stream says Hello at cursor.
    public init(cursor: Int64 = 0) {
        connection.push(.hello(.with { $0.cursor = cursor }))
    }

    public func connect() async throws -> any StreamConnection {
        connection
    }
}

/// ScriptedStreamConnection hands out the frames pushed to it, in order, and answers the pings of
/// the client as the service does; it swallows the rest of what the client sends.
public final class ScriptedStreamConnection: StreamConnection {
    private struct State {
        var incoming: [Data] = []
        var reader: CheckedContinuation<Data, Error>?
        var closed = false
    }

    private let state = Mutex(State())

    init() {}

    /// Makes the service write frame.
    public func push(_ frame: Hubloo_V1_ServerFrame.OneOf_Frame) {
        push(serialized: Self.serialized(frame))
    }

    /// The bytes of frame as the service writes them, for a test that encodes its frames before it
    /// measures.
    public static func serialized(_ frame: Hubloo_V1_ServerFrame.OneOf_Frame) -> Data {
        var message = Hubloo_V1_ServerFrame()
        message.frame = frame
        return (try? message.serializedData()) ?? Data()
    }

    /// Makes the service write the frame of data, which serialized(_:) encoded.
    public func push(serialized data: Data) {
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

    /// Makes the service send text, streamed into the item itemID of the session sessionID.
    public func pushText(_ text: String, offset: Int, item itemID: String, session sessionID: String) {
        push(
            .live(
                .with {
                    $0.sessionID = sessionID
                    $0.textDelta = .with {
                        $0.itemID = itemID
                        $0.text = text
                        $0.offset = Int64(offset)
                    }
                }))
    }

    /// Makes the service send session, added or changed, as the event of sequence seq.
    public func pushSession(_ session: Hubloo_V1_Session, seq: Int64) {
        push(
            .event(
                .with {
                    $0.seq = seq
                    $0.session = session
                }))
    }

    /// Makes the service send item, added or changed, as the event of sequence seq.
    public func pushItem(_ item: Hubloo_V1_Item, seq: Int64) {
        push(
            .event(
                .with {
                    $0.seq = seq
                    $0.item = item
                }))
    }

    /// send answers a Ping with its Pong, as the service does. The client drops a stream that leaves
    /// its pings unanswered for long, as one a test keeps quiet while another test holds the main
    /// actor on a busy machine.
    public func send(_ message: Data) async throws {
        guard case .ping(let ping) = try? Hubloo_V1_ClientFrame(serializedBytes: message).frame else { return }
        push(.pong(.with { $0.nonce = ping.nonce }))
    }

    public func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let ready = state.withLock { state -> Result<Data, Error>? in
                if !state.incoming.isEmpty { return .success(state.incoming.removeFirst()) }
                if state.closed { return .failure(CancellationError()) }
                state.reader = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    public func close() {
        let reader = state.withLock { state in
            state.closed = true
            defer { state.reader = nil }
            return state.reader
        }
        reader?.resume(throwing: CancellationError())
    }
}
