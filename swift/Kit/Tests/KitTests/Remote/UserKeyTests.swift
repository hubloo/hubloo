import Foundation
import Synchronization
import Testing

@testable import Kit

/// runUserKeyContract checks what every UserKey must do, from a store without a key.
func runUserKeyContract(_ keys: some UserKey) async throws {
    #expect(try await keys.existingKey() == nil)
    #expect(try await keys.previousKey() == nil)
    #expect(try await keys.heldKeys().isEmpty)
    await #expect(throws: RemoteMachineError.noPersonKey) { try await keys.replaceKey() }

    let first = try await keys.key()
    #expect(try await keys.key() == first)
    #expect(try await keys.existingKey() == first)
    #expect(try await keys.heldKeys() == [first])

    let change = try await keys.replaceKey()
    #expect(change.old == first)
    #expect(change.new != first)
    #expect(try await keys.key() == change.new)
    #expect(try await keys.previousKey() == first)
    #expect(try await keys.heldKeys() == [change.new, first])

    let again = try await keys.replaceKey()
    #expect(again.old == first)
    #expect(again.new == change.new)

    try await keys.forgetKeys([first])
    #expect(try await keys.previousKey() == nil)
    #expect(try await keys.heldKeys() == [change.new])
    #expect(try await keys.key() == change.new)
    let next = try await keys.replaceKey()
    #expect(next.old == change.new)
    #expect(next.new != change.new && next.new != first)
}

@Suite struct UserKeyTests {
    @Test func inMemoryKeepsTheContract() async throws {
        try await runUserKeyContract(InMemoryUserKey())
    }

    @Test func itemsOfTheKeychainKeepTheContract() async throws {
        try await runUserKeyContract(KeychainUserKey(items: MemoryKeyItems(), place: .iCloud))
    }

    /// The iCloud Keychain needs a signed process with the keychain entitlements, so it runs only when
    /// HUBLOO_KEYCHAIN_TESTS=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HUBLOO_KEYCHAIN_TESTS"] == "1"))
    func iCloudKeychainKeepsTheContract() async throws {
        let store = KeychainSecretStore(service: "com.hubloo.keys.tests")
        for account in try store.accounts() { try store.setValue(nil, account: account) }
        try await runUserKeyContract(KeychainUserKey(items: store, place: .iCloud))
        for account in try store.accounts() { try store.setValue(nil, account: account) }
    }

    @Test func keepsTheKeysInTheICloudKeychainSynchronizable() {
        let query = KeychainSecretStore(service: KeychainUserKey.service).query(account: "person-key.k")

        #expect(KeychainUserKey.service == "com.hubloo.keys")
        #expect(query[kSecAttrService] as? String == "com.hubloo.keys")
        #expect(query[kSecAttrSynchronizable] as? Bool == true)
        #expect(query[kSecUseDataProtectionKeychain] as? Bool == true)
        #expect(KeychainSecretStore(service: KeychainUserKey.service).query(account: nil)[kSecAttrAccount] == nil)
    }

    @Test func keepsEachKeyAsAnItemOfItsOwnAndNamesTheCurrentOne() async throws {
        let items = MemoryKeyItems()
        let key = try await KeychainUserKey(items: items, place: .iCloud).key()

        #expect(items.accounts() == ["current-person-key", "person-key.\(key.keyID)"])
        #expect(items.value(account: "current-person-key") == key.keyID)
        #expect(Data(base64Encoded: items.value(account: "person-key.\(key.keyID)") ?? "")?.count == 32)
        #expect(try await KeychainUserKey(items: items, place: .iCloud).existingKey() == key)
    }

    @Test func holdsTheKeysTwoDevicesMadeBeforeTheKeychainSynced() async throws {
        let first = PersonKey.generate()
        let second = PersonKey.generate()
        let items = MemoryKeyItems()
        for key in [first, second] {
            items.setValue(key.rawRepresentation.base64EncodedString(), account: "person-key.\(key.keyID)")
        }
        items.setValue(second.keyID, account: "current-person-key")
        let keys = KeychainUserKey(items: items, place: .iCloud)

        #expect(try await keys.key() == second)
        #expect(try await keys.heldKeys() == [second, first])

        items.setValue(PersonKey.generate().keyID, account: "current-person-key")
        let smallest = [first, second].min { $0.keyID < $1.keyID }
        #expect(try await keys.key() == smallest)
        #expect(try await keys.heldKeys().count == 2)
    }

    @Test func makesNoKeyWhereItWouldNotLast() async throws {
        let keys = KeychainUserKey(items: MemoryKeyItems(), place: .memory(errSecNotAvailable))

        await #expect(throws: RemoteMachineError.keyNotKept) { try await keys.key() }
        #expect(try await keys.existingKey() == nil)
        #expect(keys.place == .memory(errSecNotAvailable))
    }

    @Test func callsAtOnceMakeOneKey() async throws {
        let keys = KeychainUserKey(items: MemoryKeyItems(), place: .iCloud)

        let made = try await withThrowingTaskGroup(of: PersonKey.self) { group in
            for _ in 0..<20 { group.addTask { try await keys.key() } }
            return try await group.reduce(into: Set<String>()) { $0.insert($1.keyID) }
        }

        #expect(made.count == 1)
    }

    @Test func leavesOutAnItemThatIsNotTheKeyOfItsName() async throws {
        let key = PersonKey.generate()
        let items = MemoryKeyItems([
            "person-key.garbage": "not a key", "person-key.other": key.rawRepresentation.base64EncodedString(),
        ])
        let keys = KeychainUserKey(items: items, place: .iCloud)

        #expect(try await keys.existingKey() == nil)
        let made = try await keys.key()
        #expect(made != key)
        #expect(try await keys.heldKeys() == [made])
    }

    @Test func aChangeCutShortBetweenItsWritesReadsAsNoChange() async throws {
        let items = MemoryKeyItems()
        let key = try await KeychainUserKey(items: items, place: .iCloud).key()
        items.setValue(key.keyID, account: "previous-person-key")
        let keys = KeychainUserKey(items: items, place: .iCloud)

        #expect(try await keys.previousKey() == nil)
        let change = try await keys.replaceKey()
        #expect(change.old == key)
        #expect(change.new != key)
    }

    @Test func forgetsTheKeysGivenAndNoOther() async throws {
        let others = [PersonKey.generate(), PersonKey.generate()].sorted { $0.keyID < $1.keyID }
        let items = MemoryKeyItems()
        for key in others {
            items.setValue(key.rawRepresentation.base64EncodedString(), account: "person-key.\(key.keyID)")
        }
        let keys = KeychainUserKey(items: items, place: .iCloud)
        let change = try await keys.replaceKey()

        try await keys.forgetKeys([change.old])

        #expect(change.old == others[0])
        #expect(
            items.accounts()
                == ["current-person-key", "person-key.\(change.new.keyID)", "person-key.\(others[1].keyID)"].sorted())
        #expect(try await keys.heldKeys() == [change.new, others[1]])
    }

    @Test func readsEachItemOnceAKeyIsAskedFor() async throws {
        let items = CountingKeyItems()
        let keys = KeychainUserKey(items: items, place: .iCloud)
        let first = try await keys.key()
        _ = try await keys.replaceKey()
        items.setValue(PersonKey.generate().rawRepresentation.base64EncodedString(), account: "person-key.x")
        items.resetCounts()

        let held = try await keys.heldKeys()

        #expect(held.count == 2)
        #expect(held.last == first)
        #expect(items.counts == (accounts: 1, values: 5))
    }
}

/// CountingKeyItems keeps the items in memory and counts the reads of the keychain they stand for.
private final class CountingKeyItems: KeyItems {
    private let items = MemoryKeyItems()
    private let reads = Mutex((accounts: 0, values: 0))

    var counts: (accounts: Int, values: Int) { reads.withLock { $0 } }

    func resetCounts() { reads.withLock { $0 = (0, 0) } }

    func value(account: String) -> String? {
        reads.withLock { $0.values += 1 }
        return items.value(account: account)
    }

    func setValue(_ value: String?, account: String) { items.setValue(value, account: account) }

    func accounts() -> [String] {
        reads.withLock { $0.accounts += 1 }
        return items.accounts()
    }
}
