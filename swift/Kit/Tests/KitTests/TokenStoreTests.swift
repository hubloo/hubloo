import Testing

@testable import Kit

/// TokenStoreContract is the behaviour every TokenStore implementation passes.
enum TokenStoreContract {
    static func run(_ store: some TokenStore) async throws {
        #expect(try await store.token(for: "github") == nil)

        try await store.setToken("first", for: "github")
        try await store.setToken("other", for: "gitlab")
        #expect(try await store.token(for: "github") == "first")

        try await store.setToken("second", for: "github")
        #expect(try await store.token(for: "github") == "second")

        try await store.removeToken(for: "github")
        #expect(try await store.token(for: "github") == nil)
        #expect(try await store.token(for: "gitlab") == "other")

        try await store.removeToken(for: "github")
    }
}

@Suite struct InMemoryTokenStoreTests {
    @Test func passesTheContract() async throws {
        try await TokenStoreContract.run(InMemoryTokenStore())
    }
}
