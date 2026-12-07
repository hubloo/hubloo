import Foundation
import SwiftProtobuf

/// The health of the service of a machine.
public struct Health: Decodable, Sendable, Equatable {
    public var status: String
    public var version: String
    public var commit: String
}

/// An error the API of a machine answered, with its stable code.
public struct APIError: Error, Equatable {
    public var status: Int
    public var code: String
    public var message: String

    /// Creates an error as the API answers it, for a transport that does not read it from bytes: a
    /// fake in the tests of the screens.
    public init(status: Int, code: String, message: String) {
        self.status = status
        self.code = code
        self.message = message
    }

    /// The error a failed answer carries in its protobuf envelope, UNKNOWN when it carries none.
    init(_ response: HTTPResponse) {
        // An empty body decodes as an empty envelope: its code is empty rather than missing.
        let envelope = try? Hubloo_V1_Error(serializedBytes: response.body)
        let code = envelope?.code ?? ""
        self.init(status: response.status, code: code.isEmpty ? "UNKNOWN" : code, message: envelope?.message ?? "")
    }
}

/// The client of the API of one machine. It asks for binary protobuf, the fastest encoding.
public struct ServiceClient: Sendable {
    public let transport: any Transport

    public init(transport: any Transport) {
        self.transport = transport
    }

    /// Asks the service whether it runs, and which build it is.
    public func health() async throws -> Health {
        let response = try await transport.send(HTTPRequest(method: "GET", path: "/v1/health"))
        guard response.status == 200 else { throw HTTPError.unexpectedStatus(response.status) }
        return try JSONDecoder().decode(Health.self, from: response.body)
    }

    /// Returns the identity and the capabilities of the machine.
    public func machine() async throws -> Hubloo_V1_Machine {
        let response: Hubloo_V1_GetMachineResponse = try await get("/v1/machine")
        return response.machine
    }

    /// The media type of binary protobuf.
    static let protobuf = "application/x-protobuf"

    /// Sends a GET and decodes the answer as Answer, or throws the error the API answered.
    func get<Answer: SwiftProtobuf.Message>(_ path: String) async throws -> Answer {
        try await call("GET", path)
    }

    /// Sends a request with body in protobuf, when there is one, within timeout, the one of the
    /// transport when nil, and decodes the answer as Answer, or throws the error the API answered.
    func call<Answer: SwiftProtobuf.Message>(
        _ method: String, _ path: String, body: (any SwiftProtobuf.Message)? = nil, timeout: Duration? = nil
    ) async throws -> Answer {
        var headers = ["Accept": Self.protobuf]
        var data = Data()
        if let body {
            headers["Content-Type"] = Self.protobuf
            data = try body.serializedData()
        }
        let response = try await transport.send(
            HTTPRequest(method: method, path: path, headers: headers, body: data, timeout: timeout))
        guard (200..<300).contains(response.status) else { throw APIError(response) }
        return try Answer(serializedBytes: response.body)
    }
}
