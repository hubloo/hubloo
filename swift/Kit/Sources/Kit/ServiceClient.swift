import Foundation

/// The health of the service of a machine.
public struct Health: Decodable, Sendable, Equatable {
    public var status: String
    public var version: String
    public var commit: String
}

/// The client of the API of one machine.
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
}
