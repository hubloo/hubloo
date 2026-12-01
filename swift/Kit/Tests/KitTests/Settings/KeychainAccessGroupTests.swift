import Foundation
import Security
import Testing

@testable import Kit

@Suite struct KeychainAccessGroupTests {
    @Test func namesTheGroupOfTheTeamOfTheInfoPlist() {
        #expect(KeychainAccessGroup.shared(in: ["HublooTeamIdentifier": " ABCDE12345\n"]) == "ABCDE12345.com.hubloo")
    }

    @Test(
        arguments: [
            nil, [:], ["HublooTeamIdentifier": ""], ["HublooTeamIdentifier": "  "],
            ["HublooTeamIdentifier": "$(DEVELOPMENT_TEAM)"], ["HublooTeamIdentifier": 42],
        ] as [[String: any Sendable]?])
    func hasNoGroupWhenNoTeamSignedTheBuild(_ info: [String: any Sendable]?) {
        #expect(KeychainAccessGroup.shared(in: info) == nil)
    }

    @Test func theSecretsOfTheICloudKeychainTakeTheGroup() {
        let shared = KeychainSecretStore(accessGroup: "ABCDE12345.com.hubloo").query(.gitHubToken)
        #expect(shared[kSecAttrAccessGroup] as? String == "ABCDE12345.com.hubloo")
        #expect(shared[kSecAttrSynchronizable] as? Bool == true)
        #expect(shared[kSecUseDataProtectionKeychain] as? Bool == true)
        #expect(shared[kSecAttrAccount] as? String == "github-token")

        #expect(KeychainSecretStore().query(.gitHubToken)[kSecAttrAccessGroup] == nil)
    }

    @Test func theLoginKeychainNeverTakesTheGroup() {
        let store = KeychainSecretStore(scope: .thisDevice, accessGroup: "ABCDE12345.com.hubloo")
        #expect(store.query(.gitHubToken)[kSecAttrAccessGroup] == nil)
        #expect(store.query(.gitHubToken)[kSecUseDataProtectionKeychain] == nil)
    }

    @Test func theCacheKeyTakesTheGroupAndStaysOnTheDevice() {
        let shared = KeychainCacheKeyStore(accessGroup: "ABCDE12345.com.hubloo").query
        #expect(shared[kSecAttrAccessGroup] as? String == "ABCDE12345.com.hubloo")
        #expect(shared[kSecAttrSynchronizable] as? Bool == false)

        #expect(KeychainCacheKeyStore().query[kSecAttrAccessGroup] == nil)
    }
}
