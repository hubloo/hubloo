import Foundation
import Kit
import SwiftProtobuf
import Synchronization

/// FakeTransport answers the requests of a ServiceClient with protobuf messages chosen by method and
/// path, without the query, and records the requests.
public final class FakeTransport: Transport {
    public typealias Handler = @Sendable (HTTPRequest) throws -> SwiftProtobuf.Message

    private let state = Mutex<(handlers: [String: Handler], requests: [HTTPRequest])>(([:], []))

    /// FakeTransport answers nothing until told: an unknown route answers 404.
    public init() {}

    /// requests are the requests sent so far, in order.
    public var requests: [HTTPRequest] { state.withLock { $0.requests } }

    /// on answers method on path with what handler returns.
    public func on(_ method: String, _ path: String, _ handler: @escaping Handler) {
        state.withLock { $0.handlers["\(method) \(path)"] = handler }
    }

    /// on answers method on path with message.
    public func on(_ method: String, _ path: String, answer message: some SwiftProtobuf.Message & Sendable) {
        on(method, path) { _ in message }
    }

    /// on answers method on path with the error of the service of code, under status.
    public func on(_ method: String, _ path: String, failWith code: String, status: Int = 404) {
        on(method, path) { _ in throw Failure(status: status, code: code) }
    }

    /// Failure is what a handler throws to answer an error of the service, as the service writes it.
    public struct Failure: Error {
        public let status: Int
        public let code: String

        public init(status: Int, code: String) {
            self.status = status
            self.code = code
        }
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let route = "\(request.method) \(request.path.split(separator: "?", maxSplits: 1)[0])"
        let handler = state.withLock { state in
            state.requests.append(request)
            return state.handlers[route]
        }
        guard let handler else { return try Self.error(status: 404, code: "NOT_FOUND") }
        do {
            return HTTPResponse(status: 200, headers: [:], body: try handler(request).serializedData())
        } catch let failure as Failure {
            return try Self.error(status: failure.status, code: failure.code)
        }
    }

    private static func error(status: Int, code: String) throws -> HTTPResponse {
        let envelope = Hubloo_V1_Error.with { $0.code = code }
        return HTTPResponse(status: status, headers: [:], body: try envelope.serializedData())
    }
}

/// OfflineStreamTransport is a stream that never opens: the store keeps what it was given, and the
/// commands still reach the FakeTransport.
public struct OfflineStreamTransport: StreamTransport {
    public init() {}

    public func connect() async throws -> any StreamConnection {
        try await Task.sleep(for: .seconds(86_400))
        throw CancellationError()
    }
}

/// LocalFakeTransport carries the requests of a FakeTransport as the socket of a service of this Mac
/// does (LocalTransport): the secrets of a session go through it in clear to a service without keys.
public struct LocalFakeTransport: LocalTransport {
    public let fake: FakeTransport

    /// LocalFakeTransport carries the requests of fake.
    public init(_ fake: FakeTransport) {
        self.fake = fake
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await fake.send(request)
    }
}

extension Store {
    /// connected follows machine through transport, its stream never opening, holding sessions; a
    /// local machine is reached as through the socket of this Mac.
    @MainActor
    public static func connected(
        machine machineID: String, transport: FakeTransport, sessions: [Hubloo_V1_Session] = [], local: Bool = false
    ) async -> Store {
        let store = Store(snapshot: StoreSnapshot(machines: [machineID: .init(sessions: sessions)]))
        let client = ServiceClient(transport: local ? LocalFakeTransport(transport) : transport)
        await store.connect(machine: machineID, client: client, transport: OfflineStreamTransport())
        return store
    }
}

extension Store {
    /// preparedInClear is snapshot prepared for the machine machineID as Store.prepare makes it for a
    /// service without keys reached through the socket of this Mac, which takes it in clear: what a
    /// test hands a command that takes prepared settings.
    @MainActor
    public static func preparedInClear(_ snapshot: SessionSnapshot, machineID: String = "mac") async throws
        -> PreparedSnapshot
    {
        let transport = FakeTransport()
        transport.on("GET", "/v1/machine", answer: Hubloo_V1_GetMachineResponse.with { $0.machine.id = machineID })
        let store = await Store.connected(machine: machineID, transport: transport, local: true)
        defer { Task { await store.disconnect(machine: machineID) } }
        return try await store.prepare(snapshot, for: machineID, pinnedKeyID: nil)
    }
}
