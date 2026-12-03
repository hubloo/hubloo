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

    /// The iCloud Keychain needs a signed process with the keychain entitlements, so it runs only when
    /// HUBLOO_KEYCHAIN_TESTS=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HUBLOO_KEYCHAIN_TESTS"] == "1"))
    func iCloudKeychainKeepsTheContract() async throws {
        try await runSecretStoreContract(KeychainSecretStore(service: "com.hubloo.secrets.tests"))
    }

    /// The login keychain writes into the keychain of the user, so it runs only when
    /// HUBLOO_KEYCHAIN_TESTS=1 too.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HUBLOO_KEYCHAIN_TESTS"] == "1"))
    func loginKeychainKeepsTheContract() async throws {
        try await runSecretStoreContract(KeychainSecretStore(service: "com.hubloo.secrets.tests", scope: .thisDevice))
    }

    @Test func aMissingEntitlementFallsBackToTheLoginKeychain() {
        #expect(
            chooseSecretStore(iCloud: { errSecMissingEntitlement }, thisDevice: { errSecItemNotFound }) == .thisDevice)
        #expect(chooseSecretStore(iCloud: { errSecMissingEntitlement }, thisDevice: { errSecSuccess }) == .thisDevice)
    }

    @Test func aFailingLoginKeychainFallsBackToMemory() {
        let place = chooseSecretStore(iCloud: { errSecMissingEntitlement }, thisDevice: { errSecInteractionNotAllowed })
        #expect(place == .memory(errSecInteractionNotAllowed))
    }

    @Test(arguments: [errSecItemNotFound, errSecSuccess, errSecInteractionNotAllowed, errSecNotAvailable])
    func anyOtherAnswerOfTheICloudKeychainKeepsIt(status: OSStatus) {
        var probedThisDevice = false
        let place = chooseSecretStore(
            iCloud: { status },
            thisDevice: {
                probedThisDevice = true
                return errSecItemNotFound
            })
        #expect(place == .iCloud)
        #expect(!probedThisDevice)
    }

    @Test func theProbesDeleteAnItemNoStoreWrites() {
        #expect(!SecretKey.allCases.map(\.rawValue).contains(KeychainSecretStore.probeAccount))
    }

    @Test(arguments: [
        (errSecSuccess, false, KeychainSecretStore.LoginKeychainPlan.update),
        (errSecSuccess, true, .delete),
        (errSecItemNotFound, false, .add),
        (errSecItemNotFound, true, .nothing),
        (errSecNotAvailable, false, .fail(.keychain(errSecNotAvailable))),
        (errSecAuthFailed, false, .reclaim),
        (errSecAuthFailed, true, .reclaim),
        (errSecInteractionNotAllowed, false, .reclaim),
        (errSecInteractionNotAllowed, true, .reclaim),
    ])
    func anUnlockedLoginKeychainChangesAsTheReadSays(
        read: OSStatus, removing: Bool, plan: KeychainSecretStore.LoginKeychainPlan
    ) {
        #expect(KeychainSecretStore.plan(read: read, removing: removing, unlocked: { true }) == plan)
    }

    @Test(arguments: [errSecAuthFailed, errSecInteractionNotAllowed], [false, true])
    func aLockedLoginKeychainFailsTheChangeWithoutDeleting(read: OSStatus, removing: Bool) {
        let plan = KeychainSecretStore.plan(read: read, removing: removing, unlocked: { false })
        #expect(plan == .fail(.keychain(errSecInteractionNotAllowed)))
    }

    @Test func theLockIsOnlyCheckedForAWithheldItem() {
        var checked = false
        let unlocked = {
            checked = true
            return true
        }
        for read in [errSecSuccess, errSecItemNotFound, errSecNotAvailable] {
            _ = KeychainSecretStore.plan(read: read, removing: false, unlocked: unlocked)
        }
        #expect(!checked)
    }

    @Test func anItemOfAnotherBuildThatStaysFailsTheChange() {
        typealias Store = KeychainSecretStore
        #expect(Store.reclaimError(delete: errSecSuccess, service: "svc") == nil)
        #expect(Store.reclaimError(delete: errSecItemNotFound, service: "svc") == nil)
        #expect(
            Store.reclaimError(delete: errSecInvalidOwnerEdit, service: "svc") == .ownedByAnotherBuild(service: "svc"))
        #expect(Store.reclaimError(delete: errSecAuthFailed, service: "svc") == .ownedByAnotherBuild(service: "svc"))
        #expect(Store.reclaimError(delete: errSecNotAvailable, service: "svc") == .keychain(errSecNotAvailable))
    }

    @Test func theItemOfAnotherBuildSaysWhereToRemoveIt() {
        let secrets = SecretStoreError.ownedByAnotherBuild(service: "com.hubloo.secrets").description
        #expect(secrets.contains("Keychain Access"))
        #expect(secrets.contains("remove the com.hubloo.secrets items"))
        #expect(
            SecretStoreError.ownedByAnotherBuild(service: "com.hubloo.keys").description.contains("com.hubloo.keys"))
    }

    @Test func onlyTheLoginKeychainWithholdsWithoutAsking() {
        #expect(KeychainSecretStore.isWithheld(errSecInteractionNotAllowed))
        #expect(KeychainSecretStore.isWithheld(errSecAuthFailed))
        #expect(!KeychainSecretStore.isWithheld(errSecItemNotFound))
    }

    @Test func iCloudItemsAreSynchronizableItemsOfTheDataProtectionKeychain() {
        let query = KeychainSecretStore(service: "svc").query(.gitHubToken)
        #expect(query[kSecClass] as? String == kSecClassGenericPassword as String)
        #expect(query[kSecAttrService] as? String == "svc")
        #expect(query[kSecAttrAccount] as? String == "github-token")
        #expect(query[kSecAttrSynchronizable] as? Bool == true)
        #expect(query[kSecUseDataProtectionKeychain] as? Bool == true)
    }

    @Test func thisDeviceItemsStayInTheLoginKeychain() {
        let query = KeychainSecretStore(service: "svc", scope: .thisDevice).query(.gitHubToken)
        #expect(query[kSecAttrAccount] as? String == "github-token")
        #expect(query[kSecAttrSynchronizable] == nil)
        #expect(query[kSecUseDataProtectionKeychain] == nil)
        #expect(query[kSecUseAuthenticationUI] as? String == kSecUseAuthenticationUIFail as String)
    }

    @Test func itemsAreReadableAfterTheFirstUnlockOnEveryDevice() {
        for scope in [KeychainSecretStore.Scope.iCloud, .thisDevice] {
            let attributes = KeychainSecretStore(scope: scope).attributes(Data("gho_x".utf8))
            #expect(attributes[kSecAttrAccessible] as? String == kSecAttrAccessibleAfterFirstUnlock as String)
            #expect(attributes[kSecValueData] as? Data == Data("gho_x".utf8))
        }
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
