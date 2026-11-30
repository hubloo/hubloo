import Foundation
import Testing

@testable import Kit

@Suite struct HTTPCodecTests {
    @Test func encodesAGet() {
        let data = HTTPCodec.encode(HTTPRequest(method: "GET", path: "/v1/health"))
        #expect(
            String(bytes: data, encoding: .utf8)
                == "GET /v1/health HTTP/1.1\r\nHost: hubloo\r\nConnection: close\r\n\r\n")
    }

    @Test func encodesABodyWithItsLength() {
        let request = HTTPRequest(
            method: "POST", path: "/v1/x", headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
        let text = String(bytes: HTTPCodec.encode(request), encoding: .utf8) ?? ""
        #expect(text.hasSuffix("Content-Type: application/json\r\nContent-Length: 2\r\n\r\n{}"))
    }

    @Test func decodesALengthDelimitedAnswer() throws {
        let raw = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}extra"
        let response = try HTTPCodec.decode(Data(raw.utf8))
        #expect(response.status == 200)
        #expect(response.headers["content-type"] == "application/json")
        #expect(response.body == Data("{}".utf8))
    }

    @Test func decodesAChunkedAnswer() throws {
        let raw = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n"
        let response = try HTTPCodec.decode(Data(raw.utf8))
        #expect(response.body == Data("abcde".utf8))
    }

    @Test func decodesAnAnswerReadUntilClosed() throws {
        let response = try HTTPCodec.decode(Data("HTTP/1.1 204 No Content\r\n\r\n".utf8))
        #expect(response.status == 204)
        #expect(response.body.isEmpty)
    }

    @Test(arguments: [
        "garbage",
        "HTTP/1.1 OK\r\n\r\n",
        "HTTP/1.1 200 OK\r\nno colon\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nshort",
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n",
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n-1\r\nabc\r\n0\r\n\r\n",
    ])
    func refusesAMalformedAnswer(raw: String) {
        #expect(throws: HTTPError.malformedResponse) { try HTTPCodec.decode(Data(raw.utf8)) }
    }
}
