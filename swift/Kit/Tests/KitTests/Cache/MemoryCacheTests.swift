import Testing

@testable import Kit

@Suite struct MemoryCacheTests {
    @Test func passesTheContract() async throws {
        try await CacheContract { MemoryCache() }.run()
    }
}
