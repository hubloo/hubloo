import Foundation

/// Gate gets the requests to a machine past what stands in front of it on the network, as Cloudflare
/// Access: each request passes the gate of its machine, then is signed. Nothing else knows what stands
/// there.
public protocol Gate: Sendable {
    /// pass returns request with what the gate needs to let it through, such as headers of its own.
    func pass(_ request: HTTPRequest) async throws -> HTTPRequest
}

/// OpenGate is the gate of a machine nothing stands in front of: it lets every request go as it is.
public struct OpenGate: Gate {
    public init() {}

    public func pass(_ request: HTTPRequest) async throws -> HTTPRequest { request }
}

extension MachineGate {
    /// gate returns the Gate that passes what stands in front of a machine.
    public func gate() -> any Gate {
        switch self {
        case .open: OpenGate()
        }
    }
}
