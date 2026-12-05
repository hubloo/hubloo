import Foundation
import Testing

@testable import Kit

private func colony(problem: String = "") -> Hubloo_V1_Tool {
    .with {
        $0.name = "colony"
        $0.title = "Colony"
        $0.version = "v0.1.0"
        $0.problem = problem
    }
}

@Suite struct ToolClientTests {
    private let transport = FakeHTTPTransport()
    private var client: ServiceClient { ServiceClient(transport: transport) }

    @Test func readsTheToolsOfTheMachine() async throws {
        transport.on(
            "GET", "/v1/machine/tools", answer: Hubloo_V1_ListToolsResponse.with { $0.tools = [colony()] })

        #expect(try await client.tools() == [colony()])
    }

    @Test func throwsForAServiceOlderThanTheRoute() async {
        await #expect(throws: APIError(status: 404, code: "NOT_FOUND", message: "")) { try await client.tools() }
    }
}

@MainActor @Suite struct StoreToolsTests {
    let http = FakeHTTPTransport()

    func connectedStore() async -> Store {
        let store = Store()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        return store
    }

    @Test func keepsTheToolsOfEachMachine() async throws {
        let store = await connectedStore()
        http.on(
            "GET", "/v1/machine/tools",
            answer: Hubloo_V1_ListToolsResponse.with { $0.tools = [colony(problem: "TOOL_OUTDATED")] })

        #expect(store.tools(of: "m1") == nil)
        try await store.loadTools(of: "m1")

        #expect(store.tools(of: "m1") == [colony(problem: "TOOL_OUTDATED")])
        #expect(store.tools(of: "m2") == nil)
        await store.disconnect(machine: "m1")
        #expect(store.tools(of: "m1") == nil)
    }

    @Test func forgetsTheToolsItCannotReadAgain() async throws {
        let store = await connectedStore()
        http.on("GET", "/v1/machine/tools", answer: Hubloo_V1_ListToolsResponse.with { $0.tools = [colony()] })
        try await store.loadTools(of: "m1")
        http.on("GET", "/v1/machine/tools") { _ in HTTPResponse(status: 500, headers: [:], body: Data()) }

        await #expect(throws: APIError.self) { try await store.loadTools(of: "m1") }

        #expect(store.tools(of: "m1") == nil)
    }

    @Test func refusesAMachineItDoesNotFollow() async {
        await #expect(throws: StoreError.unknownMachine("m9")) { try await Store().loadTools(of: "m9") }
    }
}
