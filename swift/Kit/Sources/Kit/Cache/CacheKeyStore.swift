import CryptoKit
import Foundation
import Security
import Synchronization

/// CacheKeyStore holds the key that encrypts the records of a cache. A key lost and created again
/// leaves the records sealed with the previous one unreadable, and the cache erases them.
public protocol CacheKeyStore: Sendable {
    /// key returns the key of the cache, created on first use.
    func key() throws -> SymmetricKey
}

/// InMemoryCacheKeyStore holds the key in memory, for the tests, the previews and a scratch instance
/// of the app.
public final class InMemoryCacheKeyStore: CacheKeyStore {
    private let stored = Mutex<SymmetricKey?>(nil)

    public init() {}

    public func key() -> SymmetricKey {
        stored.withLock { stored in
            if let stored { return stored }
            let key = SymmetricKey(size: .bits256)
            stored = key
            return key
        }
    }

    /// forget drops the key, as a device whose keychain lost it.
    public func forget() {
        stored.withLock { $0 = nil }
    }
}

/// CacheKeyStoreError is a failure of the keychain, with its status. It never carries the key.
public enum CacheKeyStoreError: Error, Equatable {
    case keychain(OSStatus)
}

/// KeychainCacheKeyStore keeps the key in the keychain of this device only: never synced, since the
/// cache it opens never leaves the device either, and readable once the device has been unlocked
/// after it started, so the app can open the cache in the background.
public struct KeychainCacheKeyStore: CacheKeyStore {
    /// service names the item of the key in the keychain.
    public let service: String
    /// accessGroup is the keychain group of the item (KeychainAccessGroup), nil for the default
    /// group of the app.
    public let accessGroup: String?

    public init(service: String = "com.hubloo.cache", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func key() throws -> SymmetricKey {
        if let key = try read() { return key }
        let key = SymmetricKey(size: .bits256)
        var item = query
        item[kSecValueData] = key.withUnsafeBytes { Data($0) }
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return key
        case errSecDuplicateItem:
            // Another call created the key first: both use that one.
            guard let key = try read() else { throw CacheKeyStoreError.keychain(status) }
            return key
        default:
            throw CacheKeyStoreError.keychain(status)
        }
    }

    /// remove deletes the key, for the tests.
    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CacheKeyStoreError.keychain(status)
        }
    }

    private func read() throws -> SymmetricKey? {
        var search = query
        search[kSecReturnData] = true
        search[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, data.count == 32 else {
                try remove()
                return nil
            }
            return SymmetricKey(data: data)
        case errSecItemNotFound:
            return nil
        default:
            throw CacheKeyStoreError.keychain(status)
        }
    }

    /// query finds the item of the key, in accessGroup when there is one: without it the keychain
    /// takes the first group of the entitlements of the app.
    var query: [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: "cache-key",
            kSecAttrSynchronizable: false,
            kSecUseDataProtectionKeychain: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup] = accessGroup }
        return query
    }
}
