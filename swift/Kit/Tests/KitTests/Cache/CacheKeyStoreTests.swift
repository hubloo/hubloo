import Foundation
import Testing

@testable import Kit

@Suite struct CacheKeyStoreTests {
    @Test func keepsOneKeyInMemoryUntilItIsForgotten() {
        let keys = InMemoryCacheKeyStore()
        let first = keys.key()

        #expect(keys.key() == first)
        keys.forget()
        #expect(keys.key() != first)
    }

    /// The real keychain needs a signed process with the keychain entitlements, so it runs only when
    /// HUBLOO_KEYCHAIN_TESTS=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HUBLOO_KEYCHAIN_TESTS"] == "1"))
    func keepsOneKeyInTheKeychain() throws {
        let keys = KeychainCacheKeyStore(service: "com.hubloo.cache.tests")
        try keys.remove()
        defer { try? keys.remove() }

        let first = try keys.key()

        #expect(try keys.key() == first)
        try keys.remove()
        #expect(try keys.key() != first)
    }
}
