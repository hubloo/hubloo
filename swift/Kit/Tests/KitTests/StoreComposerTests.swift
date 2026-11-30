import Foundation
import Testing

@testable import Kit

extension StoreTests {
    @Test func listsTheModelsOfASessionOnItsMachine() async throws {
        let store = await storeWithSession()
        http.on(
            "GET", "/v1/sessions/ses_1/models",
            answer: Hubloo_V1_ListModelsResponse.with {
                $0.models = [.with { $0.id = "opus" }, .with { $0.id = "sonnet" }]
            })

        #expect(try await store.models(for: "ses_1").map(\.id) == ["opus", "sonnet"])
        await #expect(throws: StoreError.unknownSession("ses_9")) { try await store.models(for: "ses_9") }
        await store.disconnect(machine: "m1")
    }

    @Test func listsTheCommandsOfASession() async throws {
        let store = await storeWithSession()
        http.on(
            "GET", "/v1/sessions/ses_1/commands",
            answer: Hubloo_V1_ListCommandsResponse.with {
                $0.commands = [.with { $0.name = "review" }]
            })

        #expect(try await store.commands(for: "ses_1").map(\.name) == ["review"])
        await store.disconnect(machine: "m1")
    }

    @Test func suggestsFilesForAnEscapedQuery() async throws {
        let store = await storeWithSession()
        http.on(
            "GET", "/v1/sessions/ses_1/files",
            answer: Hubloo_V1_SuggestFilesResponse.with {
                $0.files = [.with { $0.path = "src/a&b.ts" }]
            })

        let files = try await store.suggestFiles(for: "ses_1", query: "a&b", limit: 8)

        #expect(files.map(\.path) == ["src/a&b.ts"])
        #expect(http.requests.last?.path == "/v1/sessions/ses_1/files?query=a%26b&limit=8")
        await store.disconnect(machine: "m1")
    }

    @Test func suggestsTheFirstFilesWithoutAQuery() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/files", answer: Hubloo_V1_SuggestFilesResponse())

        _ = try await store.suggestFiles(for: "ses_1", query: "", limit: 0)

        #expect(http.requests.last?.path == "/v1/sessions/ses_1/files")
        await store.disconnect(machine: "m1")
    }
}
