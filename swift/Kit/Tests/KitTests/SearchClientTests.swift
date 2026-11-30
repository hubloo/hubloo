import Foundation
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

        let results = try await store.search("auth")
        let limited = try await store.search("auth", limit: 2)

        #expect(results.map(\.hit.session.sessionID) == ["a", "b", "c"])
        #expect(results.map(\.machineID) == ["m1", "m2", "m1"])
        #expect(limited.map(\.hit.session.sessionID) == ["a", "b"])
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

        let results = try await store.search("auth")

        #expect(results.map(\.machineID) == ["m1"])
        await store.disconnect(machine: "m1")
        await store.disconnect(machine: "m2")
    }

    @Test func throwsWhenEveryMachineFails() async {
        let store = Store()
        await store.connect(
            machine: "m1", client: ServiceClient(transport: FakeHTTPTransport()), transport: FakeStreamTransport())

        await #expect(throws: APIError.self) { try await store.search("auth") }
        await store.disconnect(machine: "m1")
    }

    @Test func findsNothingWithoutMachines() async throws {
        #expect(try await Store().search("auth").isEmpty)
    }
}
