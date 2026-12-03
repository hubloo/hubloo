import Foundation
import Network

/// How the app opens the stream of a machine: a WebSocket over a Unix socket today, over the
/// network later.
public protocol StreamTransport: Sendable {
    /// Opens a connection to the stream, ready to carry messages.
    func connect() async throws -> any StreamConnection
}

/// An open stream: binary messages both ways, each one protobuf message.
public protocol StreamConnection: Sendable {
    /// Sends message.
    func send(_ message: Data) async throws
    /// Waits for the next message; throws once the connection is closed or broken.
    func receive() async throws -> Data
    /// Closes the connection; a pending receive throws.
    func close()
}

/// The stream of the local machine: a WebSocket on the Unix socket of its service.
public struct UnixSocketStreamTransport: StreamTransport {
    public let path: String
    public let streamPath: String

    public init(path: String, streamPath: String = "/v1/stream") {
        self.path = path
        self.streamPath = streamPath
    }

    /// The stream of the service of this Mac, on the socket of its data directory.
    public static var localMachine: UnixSocketStreamTransport {
        UnixSocketStreamTransport(path: UnixSocketTransport.localMachine.path)
    }

    public func connect() async throws -> any StreamConnection {
        try SocketOwner.check(path)
        let connection = NWConnection(to: .unix(path: path), using: .tcp)
        do {
            try await connection.ready()
            let socket = WebSocketConnection(bytes: NWByteStream(connection: connection))
            try await socket.upgrade(path: streamPath)
            return socket
        } catch {
            connection.cancel()
            throw error
        }
    }
}

/// A connection carrying raw bytes, under a WebSocket.
protocol ByteStream: Sendable {
    func write(_ data: Data) async throws
    /// Waits for bytes; nil once the peer has closed.
    func read() async throws -> Data?
    func close()
}

/// A ByteStream over an NWConnection.
struct NWByteStream: ByteStream {
    let connection: NWConnection

    func write(_ data: Data) async throws {
        try await connection.write(data)
    }

    func read() async throws -> Data? {
        while true {
            let (chunk, isComplete) = try await connection.readChunk()
            if !chunk.isEmpty { return chunk }
            if isComplete { return nil }
        }
    }

    func close() {
        connection.cancel()
    }
}

/// The client side of a WebSocket over a ByteStream. It answers the pings of the service itself
/// and hands out whole binary messages.
actor WebSocketConnection: StreamConnection {
    private let bytes: any ByteStream
    private let makeMask: @Sendable () -> [UInt8]
    private var decoder = WebSocketFrameDecoder()
    private var closed = false

    init(bytes: any ByteStream, makeMask: @escaping @Sendable () -> [UInt8] = WebSocketCodec.makeMask) {
        self.bytes = bytes
        self.makeMask = makeMask
    }

    /// Upgrades the connection to a WebSocket on path.
    func upgrade(path: String, key: String = WebSocketCodec.makeKey()) async throws {
        try await bytes.write(WebSocketCodec.upgradeRequest(path: path, key: key))
        try await readUpgrade(key: key)
    }

    /// Reads the answer to an upgrade proven by key, which the caller wrote.
    func readUpgrade(key: String) async throws {
        var head = Data()
        while true {
            guard let chunk = try await bytes.read() else { throw WebSocketError.closed(code: nil) }
            head.append(chunk)
            if let end = head.firstRange(of: Data("\r\n\r\n".utf8)) {
                try WebSocketCodec.checkUpgrade(head: head[..<end.lowerBound], key: key)
                decoder.append(head[end.upperBound...])
                return
            }
            guard head.count < 16 * 1024 else { throw WebSocketError.malformedUpgrade }
        }
    }

    func send(_ message: Data) async throws {
        try await write(WebSocketFrame(opcode: .binary, payload: message))
    }

    func receive() async throws -> Data {
        do {
            return try await readMessage()
        } catch let error as WebSocketError where !closed {
            await closeWith(Self.closeCode(for: error))
            throw error
        }
    }

    /// Closes the WebSocket normally, then the connection; a pending receive throws.
    nonisolated func close() {
        Task { await self.closeWith(1000) }
    }

    /// Reads frames until a whole message, answering the control frames on the way.
    private func readMessage() async throws -> Data {
        var message: Data?
        var opcode = WebSocketFrame.Opcode.binary
        while true {
            let frame = try await nextFrame()
            switch frame.opcode {
            case .ping:
                try await write(WebSocketFrame(opcode: .pong, payload: frame.payload))
            case .pong:
                break
            case .close:
                throw try await closeAnswered(frame)
            case .text, .binary, .continuation:
                if frame.opcode != .continuation { opcode = frame.opcode }
                message = try join(frame, to: message)
                guard frame.fin, let message else { continue }
                if opcode == .text, String(validating: message, as: UTF8.self) == nil {
                    throw WebSocketError.invalidText
                }
                return message
            }
        }
    }

    /// The message so far once frame is added to it: a data frame starts a message, a continuation
    /// carries one on.
    private func join(_ frame: WebSocketFrame, to message: Data?) throws(WebSocketError) -> Data {
        guard (frame.opcode == .continuation) == (message != nil) else { throw .protocolViolation }
        let joined = (message ?? Data()) + frame.payload
        guard joined.count <= WebSocketCodec.maximumMessageSize else { throw .messageTooLarge }
        return joined
    }

    /// Answers the close of the service with its code and returns the error it closes with; throws
    /// when the close frame itself breaks the protocol.
    private func closeAnswered(_ frame: WebSocketFrame) async throws -> WebSocketError {
        let payload = frame.payload
        guard payload.count != 1 else { throw WebSocketError.protocolViolation }
        guard payload.count >= 2 else {
            await closeWith(1000)
            return .closed(code: nil)
        }
        let code = UInt16(payload[payload.startIndex]) << 8 | UInt16(payload[payload.startIndex + 1])
        guard WebSocketCodec.isValidCloseCode(code) else { throw WebSocketError.protocolViolation }
        guard String(validating: payload.dropFirst(2), as: UTF8.self) != nil else { throw WebSocketError.invalidText }
        await closeWith(code)
        return .closed(code: code)
    }

    /// Sends a close frame with code, unless closed already, then closes the connection.
    private func closeWith(_ code: UInt16) async {
        guard !closed else { return }
        closed = true
        let frame = WebSocketCodec.encode(
            WebSocketFrame(opcode: .close, payload: WebSocketCodec.closePayload(code)), mask: makeMask())
        // A peer that stopped reading must not keep the connection open.
        let bytes = bytes
        _ = try? await withTimeout(.seconds(1)) { try await bytes.write(frame) }
        bytes.close()
    }

    /// The close code that tells the service why the client gives up on it.
    private static func closeCode(for error: WebSocketError) -> UInt16 {
        switch error {
        case .messageTooLarge: 1009
        case .invalidText: 1007
        default: 1002
        }
    }

    private func nextFrame() async throws -> WebSocketFrame {
        while true {
            guard !closed else { throw WebSocketError.closed(code: nil) }
            if let frame = try decoder.next() { return frame }
            guard let chunk = try await bytes.read() else {
                closed = true
                bytes.close()
                throw WebSocketError.closed(code: nil)
            }
            decoder.append(chunk)
        }
    }

    private func write(_ frame: WebSocketFrame) async throws {
        guard !closed else { throw WebSocketError.closed(code: nil) }
        try await bytes.write(WebSocketCodec.encode(frame, mask: makeMask()))
    }
}
