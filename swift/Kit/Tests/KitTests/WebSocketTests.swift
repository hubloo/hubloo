import Foundation
import Synchronization
import Testing

@testable import Kit

/// A ByteStream the test feeds, recording what is written.
private final class FakeByteStream: ByteStream {
    private struct State {
        var incoming: [Data?] = []
        var reader: CheckedContinuation<Data?, Error>?
        var written: [Data] = []
        var closed = false
    }

    private let state = Mutex(State())

    var written: [Data] { state.withLock { $0.written } }
    var closed: Bool { state.withLock { $0.closed } }

    /// Makes data arrive; nil closes the stream from the peer.
    func feed(_ data: Data?) {
        let reader = state.withLock { state -> CheckedContinuation<Data?, Error>? in
            guard let reader = state.reader else {
                state.incoming.append(data)
                return nil
            }
            state.reader = nil
            return reader
        }
        reader?.resume(returning: data)
    }

    func write(_ data: Data) async throws {
        state.withLock { $0.written.append(data) }
    }

    func read() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            let ready = state.withLock { state -> Result<Data?, Error>? in
                if state.closed { return .failure(CancellationError()) }
                if !state.incoming.isEmpty { return .success(state.incoming.removeFirst()) }
                state.reader = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    func close() {
        let reader = state.withLock { state in
            state.closed = true
            defer { state.reader = nil }
            return state.reader
        }
        reader?.resume(throwing: CancellationError())
    }
}

/// The bytes of a frame as a service writes it: unmasked.
private func serverFrame(_ opcode: UInt8, _ payload: Data, fin: Bool = true) -> Data {
    var data = Data([(fin ? 0x80 : 0) | opcode])
    if payload.count < 126 {
        data.append(UInt8(payload.count))
    } else if payload.count < 65536 {
        data.append(126)
        data.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)])
    } else {
        data.append(127)
        data.append(contentsOf: (0..<8).reversed().map { UInt8(payload.count >> ($0 * 8) & 0xFF) })
    }
    return data + payload
}

private let zeroMask: @Sendable () -> [UInt8] = { [0, 0, 0, 0] }

/// The bytes of a close frame of the client with code, masked with zeros.
private func closeFrame(_ code: UInt16) -> Data {
    WebSocketCodec.encode(
        WebSocketFrame(opcode: .close, payload: Data([UInt8(code >> 8), UInt8(code & 0xFF)])), mask: [0, 0, 0, 0])
}

@Suite struct WebSocketCodecTests {
    @Test func computesTheAcceptOfTheRFCExample() {
        #expect(WebSocketCodec.accept(for: "dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    @Test func acceptsAProvenUpgrade() throws {
        let key = "dGhlIHNhbXBsZSBub25jZQ=="
        let head =
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
        try WebSocketCodec.checkUpgrade(head: Data(head.utf8), key: key)
    }

    @Test func refusesAnotherStatus() {
        #expect(throws: WebSocketError.upgradeRefused(status: 501)) {
            try WebSocketCodec.checkUpgrade(head: Data("HTTP/1.1 501 Not Implemented".utf8), key: "k")
        }
    }

    @Test(arguments: [
        "nonsense",
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: wrong",
        "HTTP/1.1 101 Switching Protocols\r\nno colon",
    ])
    func refusesAnUnprovenUpgrade(head: String) {
        #expect(throws: WebSocketError.malformedUpgrade) {
            try WebSocketCodec.checkUpgrade(head: Data(head.utf8), key: "k")
        }
    }

    @Test func masksTheFramesOfTheClient() {
        let data = WebSocketCodec.encode(
            WebSocketFrame(opcode: .binary, payload: Data([1, 2, 3])), mask: [0xFF, 0, 0xFF, 0])
        #expect([UInt8](data) == [0x82, 0x83, 0xFF, 0, 0xFF, 0, 0xFE, 2, 0xFC])
    }

    @Test(arguments: [125, 126, 65535, 65536])
    func decodesEveryLengthEncoding(count: Int) throws {
        let payload = Data((0..<count).map { UInt8($0 % 251) })
        var decoder = WebSocketFrameDecoder()
        decoder.append(serverFrame(0x2, payload))
        #expect(try decoder.next() == WebSocketFrame(opcode: .binary, payload: payload))
        #expect(try decoder.next() == nil)
    }

    @Test func encodesEveryLengthOfTheClient() {
        for count in [125, 126, 65536] {
            let data = WebSocketCodec.encode(
                WebSocketFrame(opcode: .binary, payload: Data(count: count)), mask: [0, 0, 0, 0])
            let header = count < 126 ? 2 : count < 65536 ? 4 : 10
            #expect(data.count == header + 4 + count)
            #expect(data[1] & 0x80 != 0)
        }
    }

    @Test func decodesManyFramesInOneBuffer() throws {
        var decoder = WebSocketFrameDecoder()
        let frames = (0..<20_000).map { serverFrame(0x2, Data([UInt8($0 % 256), 1, 2, 3, 4, 5])) }
        decoder.append(frames.reduce(Data(), +))
        for index in 0..<20_000 {
            #expect(try decoder.next()?.payload.first == UInt8(index % 256))
        }
        #expect(try decoder.next() == nil)
        decoder.append(serverFrame(0x2, Data("after".utf8)))
        #expect(try decoder.next()?.payload == Data("after".utf8))
    }

    @Test func waitsForTheWholeFrame() throws {
        let bytes = serverFrame(0x2, Data("hello".utf8))
        var decoder = WebSocketFrameDecoder()
        decoder.append(bytes.prefix(3))
        #expect(try decoder.next() == nil)
        decoder.append(bytes.dropFirst(3))
        #expect(try decoder.next()?.payload == Data("hello".utf8))
    }

    @Test(arguments: [
        Data([0xC2, 0x00]),  // a reserved bit
        Data([0x83, 0x00]),  // an unknown opcode
        Data([0x09, 0x00]),  // a fragmented ping
        Data([0x82, 0x81, 1, 2, 3, 4, 5]),  // a masked frame
    ])
    func refusesABrokenFrame(bytes: Data) {
        var decoder = WebSocketFrameDecoder()
        decoder.append(bytes)
        #expect(throws: WebSocketError.protocolViolation) { try decoder.next() }
    }

    @Test func refusesAnOversizedFrame() {
        var decoder = WebSocketFrameDecoder()
        decoder.append(Data([0x82, 127, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]))
        #expect(throws: WebSocketError.messageTooLarge) { try decoder.next() }
    }
}

@Suite struct WebSocketConnectionTests {
    private let bytes = FakeByteStream()

    private func upgraded() async throws -> WebSocketConnection {
        let socket = WebSocketConnection(bytes: bytes, makeMask: zeroMask)
        let key = "dGhlIHNhbXBsZSBub25jZQ=="
        bytes.feed(
            Data(
                ("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                    + "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n").utf8)
                + serverFrame(0x2, Data("first".utf8)))
        try await socket.upgrade(path: "/v1/stream", key: key)
        return socket
    }

    @Test func upgradesAndKeepsTheBytesAfterTheAnswer() async throws {
        let socket = try await upgraded()

        let request = String(data: try #require(bytes.written.first), encoding: .utf8) ?? ""
        #expect(request.hasPrefix("GET /v1/stream HTTP/1.1\r\n"))
        #expect(request.contains("Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"))
        #expect(try await socket.receive() == Data("first".utf8))
    }

    @Test func failsAnUpgradeTheServiceCloses() async {
        let socket = WebSocketConnection(bytes: bytes, makeMask: zeroMask)
        bytes.feed(nil)
        await #expect(throws: WebSocketError.closed(code: nil)) { try await socket.upgrade(path: "/", key: "k") }
    }

    @Test func sendsBinaryFrames() async throws {
        let socket = try await upgraded()

        try await socket.send(Data([7]))

        #expect(
            bytes.written.last
                == WebSocketCodec.encode(WebSocketFrame(opcode: .binary, payload: Data([7])), mask: [0, 0, 0, 0]))
    }

    @Test func answersPingsAndJoinsFragments() async throws {
        let socket = try await upgraded()
        _ = try await socket.receive()
        bytes.feed(
            serverFrame(0x2, Data("ab".utf8), fin: false) + serverFrame(0x9, Data("p".utf8))
                + serverFrame(0xA, Data()) + serverFrame(0x0, Data("cd".utf8)))

        #expect(try await socket.receive() == Data("abcd".utf8))
        #expect(
            bytes.written.last
                == WebSocketCodec.encode(WebSocketFrame(opcode: .pong, payload: Data("p".utf8)), mask: [0, 0, 0, 0]))
    }

    @Test func throwsTheCloseOfTheService() async throws {
        let socket = try await upgraded()
        _ = try await socket.receive()
        bytes.feed(serverFrame(0x8, Data([0x03, 0xE8])))

        await #expect(throws: WebSocketError.closed(code: 1000)) { try await socket.receive() }
        #expect(bytes.closed)
        #expect(bytes.written.last == closeFrame(1000))
        await #expect(throws: WebSocketError.closed(code: nil)) { try await socket.send(Data()) }
    }

    @Test(arguments: [
        (Data([0x03]), WebSocketError.protocolViolation, UInt16(1002)),  // a one-byte payload
        (Data([0x03, 0xED]), WebSocketError.protocolViolation, UInt16(1002)),  // 1005, never sent
        (Data([0x07, 0xD0]), WebSocketError.protocolViolation, UInt16(1002)),  // 2000, unassigned
        (Data([0x03, 0xE8, 0xFF]), WebSocketError.invalidText, UInt16(1007)),  // a reason not in UTF-8
    ])
    func refusesABrokenClose(payload: Data, error: WebSocketError, code: UInt16) async throws {
        let socket = try await upgraded()
        _ = try await socket.receive()
        bytes.feed(serverFrame(0x8, payload))

        await #expect(throws: error) { try await socket.receive() }
        #expect(bytes.closed)
        #expect(bytes.written.last == closeFrame(code))
    }

    @Test func refusesTextThatIsNotUTF8() async throws {
        let socket = try await upgraded()
        _ = try await socket.receive()
        bytes.feed(serverFrame(0x1, Data([0xC3]), fin: false) + serverFrame(0x0, Data([0x28])))

        await #expect(throws: WebSocketError.invalidText) { try await socket.receive() }
        #expect(bytes.written.last == closeFrame(1007))
    }

    @Test func acceptsTextInUTF8() async throws {
        let socket = try await upgraded()
        _ = try await socket.receive()
        bytes.feed(serverFrame(0x1, Data("é".utf8)))

        #expect(try await socket.receive() == Data("é".utf8))
    }

    @Test func closeSendsANormalClose() async throws {
        let socket = try await upgraded()

        socket.close()

        await eventually("the close") { bytes.closed }
        #expect(bytes.written.last == closeFrame(1000))
    }

    @Test func throwsWhenTheStreamEnds() async throws {
        let socket = try await upgraded()
        _ = try await socket.receive()
        bytes.feed(nil)

        await #expect(throws: WebSocketError.closed(code: nil)) { try await socket.receive() }
    }

    @Test func refusesAContinuationWithoutStart() async throws {
        let socket = try await upgraded()
        _ = try await socket.receive()
        bytes.feed(serverFrame(0x0, Data("x".utf8)))

        await #expect(throws: WebSocketError.protocolViolation) { try await socket.receive() }
        #expect(bytes.closed)
        #expect(bytes.written.last == closeFrame(1002))
    }

    @Test func closeUnblocksAPendingReceive() async throws {
        let socket = try await upgraded()
        _ = try await socket.receive()
        let pending = Task { try await socket.receive() }
        socket.close()

        await #expect(throws: (any Error).self) { try await pending.value }
    }
}
