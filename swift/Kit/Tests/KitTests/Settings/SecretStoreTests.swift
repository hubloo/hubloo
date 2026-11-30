import Foundation
import Testing

@testable import Kit

/// runSecretStoreContract checks what every SecretStore must do.
func runSecretStoreContract(_ store: some SecretStore) async throws {
    for key in SecretKey.allCases { try await store.setSecret(nil, for: key) }
    #expect(try await store.secret(.anthropicAPIKey) == nil)

    try await store.setSecret("sk-ant-first", for: .anthropicAPIKey)
    #expect(try await store.secret(.anthropicAPIKey) == "sk-ant-first")
    #expect(try await store.secret(.gitHubToken) == nil)

    try await store.setSecret("sk-ant-second", for: .anthropicAPIKey)
    #expect(try await store.secret(.anthropicAPIKey) == "sk-ant-second")

    try await store.setSecret("", for: .anthropicAPIKey)
    #expect(try await store.secret(.anthropicAPIKey) == nil)

    try await store.setSecret("ghu_token", for: .gitHubToken)
    try await store.setSecret(nil, for: .gitHubToken)
    #expect(try await store.secret(.gitHubToken) == nil)
    try await store.setSecret(nil, for: .gitHubToken)

    #expect(try await store.environment() == [:])
    try await store.setEnvironment(["A": "1", "B": "two words"])
    #expect(try await store.environment() == ["A": "1", "B": "two words"])
    try await store.setEnvironment([:])
    #expect(try await store.secret(.environment) == nil)
}

@Suite struct SecretStoreTests {
    @Test func inMemoryKeepsTheContract() async throws {
        try await runSecretStoreContract(InMemorySecretStore())
    }

    /// The real keychain needs a signed process with the keychain entitlements, so it runs only when
    /// HUBLOO_KEYCHAIN_TESTS=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HUBLOO_KEYCHAIN_TESTS"] == "1"))
    func keychainKeepsTheContract() async throws {
        try await runSecretStoreContract(KeychainSecretStore(service: "com.hubloo.secrets.tests"))
    }

    @Test func keychainErrorsNameTheStatus() {
        #expect(SecretStoreError.keychain(errSecMissingEntitlement).description.contains("-34018"))
        #expect(SecretStoreError.unreadable.description == "the stored secret is unreadable")
    }

    @Test func refusesAnEnvironmentThatIsNotAnObject() async {
        let store = InMemorySecretStore([.environment: "[1]"])
        await #expect(throws: SecretStoreError.unreadable) { try await store.environment() }
    }
}
