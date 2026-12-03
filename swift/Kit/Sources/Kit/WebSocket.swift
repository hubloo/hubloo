import CryptoKit
import Foundation

/// What can go wrong on a WebSocket.
public enum WebSocketError: Error, Equatable {
    /// The service answered the upgrade with another status.
    case upgradeRefused(status: Int)
    /// The answer to the upgrade does not prove the service speaks WebSocket.
    case malformedUpgrade
    /// A frame breaks the protocol.
    case protocolViolation
    /// A message is larger than the client accepts.
    case messageTooLarge
    /// A text message or a close reason is not valid UTF-8.
    case invalidText
    /// The connection is closed, with the code the service gave when it gave one.
    case closed(code: UInt16?)
}

/// A frame of the WebSocket protocol.
struct WebSocketFrame: Equatable {
    enum Opcode: UInt8 {
        case continuation = 0x0
        case text = 0x1
        case binary = 0x2
        case close = 0x8
        case ping = 0x9
        case pong = 0xA

        var isControl: Bool { rawValue & 0x8 != 0 }
    }

    var fin = true
    var opcode: Opcode
    var payload = Data()
}

/// The client side of the WebSocket protocol, written over raw bytes: Network.framework's own
/// WebSocket refuses a Unix socket endpoint, which is how the app reaches its machine.
enum WebSocketCodec {
    /// The largest message the client accepts; the frames of the stream are far smaller.
    static let maximumMessageSize = 64 << 20

    /// The request that upgrades a connection to host to a WebSocket on path, proven by key, with
    /// headers besides those of the upgrade, in the order of their names.
    static func upgradeRequest(path: String, key: String, host: String = "hubloo", headers: [String: String] = [:])
        -> Data
    {
        var head =
            "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        return Data((head + "\r\n").utf8)
    }

    /// A fresh key for an upgrade: 16 random bytes in base64.
    static func makeKey() -> String {
        Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
    }

    /// The accept value a service answers to key.
    static func accept(for key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        return Data(digest).base64EncodedString()
    }

    /// Checks the head of the answer to an upgrade proven by key, without its blank line.
    static func checkUpgrade(head: Data, key: String) throws(WebSocketError) {
        guard let text = String(data: head, encoding: .utf8) else { throw .malformedUpgrade }
        var lines = text.components(separatedBy: "\r\n")
        let status = lines.removeFirst().split(separator: " ", maxSplits: 2)
        guard status.count >= 2, status[0].hasPrefix("HTTP/1."), let code = Int(status[1]) else {
            throw .malformedUpgrade
        }
        guard code == 101 else { throw .upgradeRefused(status: code) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw .malformedUpgrade }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["upgrade"]?.lowercased() == "websocket",
            headers["sec-websocket-accept"] == accept(for: key)
        else { throw .malformedUpgrade }
    }

    /// The bytes of frame as a client writes it, its payload masked with mask.
    static func encode(_ frame: WebSocketFrame, mask: [UInt8]) -> Data {
        var data = Data([(frame.fin ? 0x80 : 0) | frame.opcode.rawValue])
        let count = frame.payload.count
        switch count {
        case ..<126:
            data.append(0x80 | UInt8(count))
        case ..<65536:
            data.append(0x80 | 126)
            data.append(contentsOf: [UInt8(count >> 8 & 0xFF), UInt8(count & 0xFF)])
        default:
            data.append(0x80 | 127)
            data.append(contentsOf: (0..<8).reversed().map { UInt8(UInt64(count) >> ($0 * 8) & 0xFF) })
        }
        data.append(contentsOf: mask)
        data.append(contentsOf: frame.payload.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        return data
    }

    /// Whether code may be sent in a close frame: the codes defined for the protocol, and those left
    /// to libraries and applications.
    static func isValidCloseCode(_ code: UInt16) -> Bool {
        switch code {
        case 1000...1003, 1007...1014, 3000...4999: true
        default: false
        }
    }

    /// The payload of a close frame with code.
    static func closePayload(_ code: UInt16) -> Data {
        Data([UInt8(code >> 8), UInt8(code & 0xFF)])
    }

    /// Four random bytes to mask a frame with.
    static func makeMask() -> [UInt8] {
        (0..<4).map { _ in UInt8.random(in: .min ... .max) }
    }
}

/// Cuts the bytes a service writes into frames, as they arrive. It reads from an offset and drops
/// the bytes read only once they are most of the buffer, so many small frames cost no copying.
struct WebSocketFrameDecoder {
    private var buffer = Data()
    private var offset = 0

    /// Adds bytes that arrived.
    mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// The next whole frame, or nil until more bytes arrive.
    mutating func next() throws(WebSocketError) -> WebSocketFrame? {
        let start = buffer.startIndex + offset
        let bytes = [UInt8](buffer[start..<min(start + 14, buffer.endIndex)])
        guard bytes.count >= 2 else { return nil }
        guard bytes[0] & 0x70 == 0, let opcode = WebSocketFrame.Opcode(rawValue: bytes[0] & 0x0F) else {
            throw .protocolViolation
        }
        // A service never masks its frames.
        guard bytes[1] & 0x80 == 0 else { throw .protocolViolation }
        let fin = bytes[0] & 0x80 != 0
        guard let (length, lengthEnd) = try Self.payloadLength(bytes) else { return nil }
        if opcode.isControl, !fin || length > 125 { throw .protocolViolation }
        guard buffer.endIndex - start >= lengthEnd + length else { return nil }
        let payload = Data(buffer[(start + lengthEnd)..<(start + lengthEnd + length)])
        offset += lengthEnd + length
        compact()
        return WebSocketFrame(fin: fin, opcode: opcode, payload: payload)
    }

    private mutating func compact() {
        if offset == buffer.count {
            buffer = Data()
            offset = 0
        } else if offset >= 64 * 1024, offset * 2 >= buffer.count {
            buffer = Data(buffer[(buffer.startIndex + offset)...])
            offset = 0
        }
    }

    /// The length of the payload of the frame starting with bytes, and where its encoding ends; nil
    /// until enough bytes arrive.
    private static func payloadLength(_ bytes: [UInt8]) throws(WebSocketError) -> (Int, Int)? {
        switch bytes[1] & 0x7F {
        case 126:
            guard bytes.count >= 4 else { return nil }
            return (Int(bytes[2]) << 8 | Int(bytes[3]), 4)
        case 127:
            guard bytes.count >= 10 else { return nil }
            let wide = bytes[2..<10].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard wide <= UInt64(WebSocketCodec.maximumMessageSize) else { throw .messageTooLarge }
            return (Int(wide), 10)
        case let length:
            return (Int(length), 2)
        }
    }
}
