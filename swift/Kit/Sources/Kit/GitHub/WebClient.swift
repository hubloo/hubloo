import Foundation

/// WebClient sends requests to services on the internet, so the code that talks to them can be tested
/// without the network.
public protocol WebClient: Sendable {
    /// Sends request and returns the body and the response, whatever its status.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// URLSessionWebClient is the WebClient of the app, over a URLSession.
public struct URLSessionWebClient: WebClient {
    /// The session the requests go through.
    public let session: URLSession

    /// Creates a client over session.
    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Sends request through the session; an answer that is not HTTP is a malformed response.
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HTTPError.malformedResponse }
        return (data, http)
    }
}
