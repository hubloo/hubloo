import Foundation

/// A request to the API of a machine.
public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    public var path: String
    public var headers: [String: String]
    public var body: Data
    /// timeout bounds the request, from connecting to the end of the answer, for a request the
    /// service may take longer to answer than the transport waits, as the join of a tool; nil for the
    /// timeout of the transport.
    public var timeout: Duration?

    public init(
        method: String, path: String, headers: [String: String] = [:], body: Data = Data(), timeout: Duration? = nil
    ) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }

    /// timeout(or:) is how long the request may take on a transport that waits fallback: its own
    /// timeout when it has one.
    func timeout(or fallback: Duration) -> Duration {
        timeout ?? fallback
    }
}

/// The answer of the API of a machine.
public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    /// The headers, keyed by their lowercased name.
    public var headers: [String: String]
    public var body: Data

    /// Creates an answer, for a transport that does not read it from bytes: a fake in the tests of
    /// the screens.
    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// What can go wrong while reading an answer.
public enum HTTPError: Error, Equatable {
    case malformedResponse
    case unexpectedStatus(Int)
}

/// Writes requests and reads answers in HTTP/1.1, for the transports that carry raw bytes.
enum HTTPCodec {
    /// The bytes of request to host, closing the connection after the answer. A Unix socket serves
    /// one host only, which its requests name hubloo.
    static func encode(_ request: HTTPRequest, host: String = "hubloo") -> Data {
        head(of: request, host: host) + request.body
    }

    /// The bytes of request to host before its body.
    static func head(of request: HTTPRequest, host: String = "hubloo") -> Data {
        var head = "\(request.method) \(request.path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n"
        for (name, value) in request.headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        if !request.body.isEmpty || request.method != "GET" {
            head += "Content-Length: \(request.body.count)\r\n"
        }
        head += "\r\n"
        return Data(head.utf8)
    }

    /// The answer in data, the whole of what the connection carried until it closed.
    static func decode(_ data: Data) throws(HTTPError) -> HTTPResponse {
        guard let separator = data.firstRange(of: Data("\r\n\r\n".utf8)),
            let head = String(data: data[..<separator.lowerBound], encoding: .utf8)
        else { throw .malformedResponse }
        var lines = head.components(separatedBy: "\r\n")
        let statusParts = lines.removeFirst().split(separator: " ", maxSplits: 2)
        guard statusParts.count >= 2, statusParts[0].hasPrefix("HTTP/1."), let status = Int(statusParts[1])
        else { throw .malformedResponse }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw .malformedResponse }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var body = Data(data[separator.upperBound...])
        if headers["transfer-encoding"]?.lowercased() == "chunked" {
            body = try dechunk(body)
        } else if let length = headers["content-length"].flatMap(Int.init) {
            guard body.count >= length else { throw .malformedResponse }
            body = body.prefix(length)
        }
        return HTTPResponse(status: status, headers: headers, body: body)
    }

    private static func dechunk(_ data: Data) throws(HTTPError) -> Data {
        var out = Data()
        var rest = data[...]
        while true {
            guard let lineEnd = rest.firstRange(of: Data("\r\n".utf8)),
                let sizeLine = String(data: rest[..<lineEnd.lowerBound], encoding: .utf8),
                let size = Int(sizeLine.split(separator: ";")[0].trimmingCharacters(in: .whitespaces), radix: 16),
                size >= 0
            else { throw .malformedResponse }
            let start = lineEnd.upperBound
            if size == 0 { return out }
            guard rest.distance(from: start, to: rest.endIndex) >= size + 2 else { throw .malformedResponse }
            let end = rest.index(start, offsetBy: size)
            out.append(rest[start..<end])
            rest = rest[rest.index(end, offsetBy: 2)...]
        }
    }
}
