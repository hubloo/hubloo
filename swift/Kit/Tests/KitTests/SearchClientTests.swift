import Foundation
import Synchronization
import Testing

@testable import Kit

private func sessionHit(_ id: String, score: Double) -> Hubloo_V1_SearchHit {
    .with {
        $0.session = .with {
            $0.sessionID = id
            $0.title = "Title of \(id)"
        }
        $0.score = score
    }
}

@Suite struct SearchClientTests {
    private let transport = FakeHTTPTransport()
    private var client: ServiceClient { ServiceClient(transport: transport) }

    @Test func searchesWithTheQueryEscaped() async throws {
        transport.on(
            "GET", "/v1/search", answer: Hubloo_V1_SearchResponse.with { $0.hits = [sessionHit("s", score: 1)] })

        let hits = try await client.search("auth & tests=ok #1", limit: 5)

        #expect(hits.map(\.session.sessionID) == ["s"])
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/v1/search?query=auth%20%26%20tests%3Dok%20%231&limit=5")
    }

    @Test func leavesTheDefaultsToTheService() async throws {
        transport.on("GET", "/v1/search", answer: Hubloo_V1_SearchResponse())

        _ = try await client.search("é")

        #expect(transport.requests.first?.path == "/v1/search?query=%C3%A9")
    }

    @Test func throwsTheErrorOfTheService() async {
        await #expect(throws: APIError.self) { try await client.search("x") }
    }
}

/// updates are the hits search yielded, in order, once it ended.
func updates(of search: AsyncThrowingStream<[SearchResult], any Error>) async throws -> [[SearchResult]] {
    var updates: [[SearchResult]] = []
    for try await hits in search { updates.append(hits) }
    return updates
}

/// UnreachableTransport is a machine out of reach: its requests wait, as for a timeout, until
/// cancelled, which it records.
private final class UnreachableTransport: Transport {
    private let state = Mutex(false)

    /// cancelled says a request was cancelled.
    var cancelled: Bool { state.withLock { $0 } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        do {
            try await Task.sleep(for: .seconds(86_400))
        } catch {
            state.withLock { $0 = true }
        }
        throw CancellationError()
    }
}

/// Updates collects the hits a search yields.
@MainActor private final class Updates {
    var all: [[SearchResult]] = []
}

@MainActor @Suite struct StoreSearchTests {
    @Test func mergesTheHitsOfEveryMachineByScore() async throws {
        let first = FakeHTTPTransport()
        first.on(
            "GET", "/v1/search",
            answer: Hubloo_V1_SearchResponse.with { $0.hits = [sessionHit("a", score: 3), sessionHit("c", score: 1)] })
        let second = FakeHTTPTransport()
        second.on("GET", "/v1/search", answer: Hubloo_V1_SearchResponse.with { $0.hits = [sessionHit("b", score: 2)] })
        let store = Store()
        await store.connect(machine: "m1", client: ServiceClient(transport: first), transport: FakeStreamTransport())
        await store.connect(machine: "m2", client: ServiceClient(transport: second), transport: FakeStreamTransport())

        let results = try await updates(of: store.search("auth")).last
        let limited = try await updates(of: store.search("auth", limit: 2)).last

        #expect(results?.map(\.hit.session.sessionID) == ["a", "b", "c"])
        #expect(results?.map(\.machineID) == ["m1", "m2", "m1"])
        #expect(limited?.map(\.hit.session.sessionID) == ["a", "b"])
        await store.disconnect(machine: "m1")
        await store.disconnect(machine: "m2")
    }

    @Test func yieldsTheHitsOfAMachineWithoutWaitingForOneOutOfReach() async {
        let working = FakeHTTPTransport()
        working.on("GET", "/v1/search", answer: Hubloo_V1_SearchResponse.with { $0.hits = [sessionHit("a", score: 1)] })
        let unreachable = UnreachableTransport()
        let store = Store()
        await store.connect(machine: "m1", client: ServiceClient(transport: working), transport: FakeStreamTransport())
        await store.connect(
            machine: "m2", client: ServiceClient(transport: unreachable), transport: FakeStreamTransport())
        let updates = Updates()

        let search = Task {
            for try await hits in store.search("auth") { updates.all.append(hits) }
        }

        await eventually("the hits of the machine that answered") { updates.all.last?.map(\.machineID) == ["m1"] }
        search.cancel()
        await eventually("the request of the machine out of reach cancelled") { unreachable.cancelled }
        #expect(updates.all.count == 1)
        await store.disconnect(machine: "m1")
        await store.disconnect(machine: "m2")
    }

    @Test func leavesOutAMachineThatFails() async throws {
        let working = FakeHTTPTransport()
        working.on("GET", "/v1/search", answer: Hubloo_V1_SearchResponse.with { $0.hits = [sessionHit("a", score: 1)] })
        let store = Store()
        await store.connect(machine: "m1", client: ServiceClient(transport: working), transport: FakeStreamTransport())
        await store.connect(
            machine: "m2", client: ServiceClient(transport: FakeHTTPTransport()), transport: FakeStreamTransport())

        let results = try await updates(of: store.search("auth")).last

        #expect(results?.map(\.machineID) == ["m1"])
        await store.disconnect(machine: "m1")
        await store.disconnect(machine: "m2")
    }

    @Test func throwsWhenEveryMachineFails() async {
        let store = Store()
        await store.connect(
            machine: "m1", client: ServiceClient(transport: FakeHTTPTransport()), transport: FakeStreamTransport())

        await #expect(throws: APIError.self) { try await updates(of: store.search("auth")) }
        await store.disconnect(machine: "m1")
    }

    @Test func findsNothingWithoutMachines() async throws {
        #expect(try await updates(of: Store().search("auth")) == [[]])
    }
}
