import Foundation
import Testing

@testable import Kit

@MainActor @Suite struct DirectoryClientTests {
    let http = FakeHTTPTransport()

    @Test func listsTheHomeWithoutAPath() async throws {
        http.on(
            "GET", "/v1/directories",
            answer: Hubloo_V1_ListDirectoriesResponse.with {
                $0.path = "/Users/alanturing"
                $0.directories = [.with { $0.name = "dev" }]
            })

        let answer = try await ServiceClient(transport: http).directories(in: "")

        #expect(answer.path == "/Users/alanturing")
        #expect(answer.directories.map(\.name) == ["dev"])
        #expect(http.requests.map(\.path) == ["/v1/directories"])
        #expect(http.requests.first?.method == "GET")
    }

    @Test func escapesThePathInTheQuery() async throws {
        http.on("GET", "/v1/directories", answer: Hubloo_V1_ListDirectoriesResponse())

        _ = try await ServiceClient(transport: http).directories(in: "/Users/me/My Projects/a&b=c+d#e?")

        #expect(http.requests.map(\.path) == ["/v1/directories?path=/Users/me/My%20Projects/a%26b%3Dc%2Bd%23e%3F"])
    }

    @Test(arguments: [(400, "INVALID_ARGUMENT"), (403, "PERMISSION_DENIED"), (404, "NOT_FOUND")])
    func throwsTheStatusTheServiceAnswered(status: Int, code: String) async {
        http.on("GET", "/v1/directories") { _ in
            HTTPResponse(
                status: status, body: (try? Hubloo_V1_Error.with { $0.code = code }.serializedData()) ?? Data())
        }

        await #expect(throws: APIError(status: status, code: code, message: "")) {
            try await ServiceClient(transport: http).directories(in: "/x")
        }
    }

    @Test func listsThroughTheMachineOfTheStore() async throws {
        http.on("GET", "/v1/directories", answer: Hubloo_V1_ListDirectoriesResponse.with { $0.path = "/srv" })
        let store = Store()
        await store.connect(machine: "mch_1", client: ServiceClient(transport: http), transport: FakeStreamTransport())

        #expect(try await store.directories(on: "mch_1", in: "/srv").path == "/srv")
        await #expect(throws: StoreError.unknownMachine("mch_2")) {
            try await store.directories(on: "mch_2", in: "/srv")
        }
        await store.disconnect(machine: "mch_1")
    }
}
