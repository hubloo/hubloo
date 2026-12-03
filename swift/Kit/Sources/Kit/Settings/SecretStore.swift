import Foundation
import OSLog
import Security
import Synchronization

/// SecretKey names a secret of the user.
public enum SecretKey: String, Sendable, CaseIterable {
    /// anthropicAPIKey is the Anthropic API key the sessions use.
    case anthropicAPIKey = "anthropic-api-key"
    /// gitHubToken is the token of the connected GitHub account.
    case gitHubToken = "github-token"
    /// environment holds the values of the environment variables of ClaudeSettings, as a JSON object
    /// by name.
    case environment
    /// claudeSettingsJSON is the settings.json of Claude Code the user writes by hand.
    case claudeSettingsJSON = "claude-settings-json"
}

/// SecretStore keeps the secrets of the user. Its implementations never log a secret.
public protocol SecretStore: Sendable {
    /// secret returns the secret of key, nil when there is none.
    func secret(_ key: SecretKey) async throws -> String?
    /// setSecret stores value under key; nil or an empty value removes the secret.
    func setSecret(_ value: String?, for key: SecretKey) async throws
}

extension SecretStore {
    /// environment returns the values of the environment variables, by name.
    public func environment() async throws -> [String: String] {
        guard let json = try await secret(.environment) else { return [:] }
        guard let values = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)) else {
            throw SecretStoreError.unreadable
        }
        return values
    }

    /// setEnvironment stores the values of the environment variables, by name.
    public func setEnvironment(_ values: [String: String]) async throws {
        guard !values.isEmpty else { return try await setSecret(nil, for: .environment) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try await setSecret(String(bytes: try encoder.encode(values), encoding: .utf8), for: .environment)
    }
}

/// InMemorySecretStore is a SecretStore that forgets everything when the process ends, for tests,
/// previews and a scratch instance of the app.
public final class InMemorySecretStore: SecretStore {
    private let secrets: Mutex<[SecretKey: String]>

    public init(_ secrets: [SecretKey: String] = [:]) {
        self.secrets = Mutex(secrets)
    }

    public func secret(_ key: SecretKey) async throws -> String? { secrets.withLock { $0[key] } }

    public func setSecret(_ value: String?, for key: SecretKey) async throws {
        secrets.withLock { $0[key] = value?.isEmpty == false ? value : nil }
    }
}

/// SecretStoreError is an error of a SecretStore. It never carries a secret.
public enum SecretStoreError: Error, Equatable, CustomStringConvertible {
    /// keychain is a failure of the keychain, with its status.
    case keychain(OSStatus)
    /// unreadable says the stored secret is not text, or not in the expected shape.
    case unreadable
    /// ownedByAnotherBuild says the login keychain holds an item of service of another build of the
    /// app, signed differently, which this one can neither read nor remove.
    case ownedByAnotherBuild(service: String)

    public var description: String {
        switch self {
        case .keychain(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
            return "keychain error \(status): \(message)"
        case .unreadable:
            return "the stored secret is unreadable"
        case .ownedByAnotherBuild(let service):
            return "the login keychain holds the secret of another build of Hubloo: "
                + "remove the \(service) items in Keychain Access"
        }
    }
}

/// KeychainSecretStore keeps the secrets in the keychain, readable once the device has been unlocked
/// after it started, so a session can start while the screen is locked.
///
/// In ``Scope/iCloud`` the items are synchronizable items of the data protection keychain: the iCloud
/// Keychain carries them to the other devices of the user, so a GitHub login made on one Mac serves
/// them all, and removing an item removes it everywhere. That keychain refuses to write for an app
/// signed without a keychain access group (errSecMissingEntitlement), while its reads only find
/// nothing; ``chooseSecretStore(iCloud:thisDevice:)`` then picks ``Scope/thisDevice``, the login
/// keychain of this Mac, which keeps the secrets across launches without syncing them.
public struct KeychainSecretStore: SecretStore {
    /// Scope is where the items live.
    public enum Scope: Sendable, Equatable {
        /// iCloud is the iCloud Keychain, synced across the devices of the user.
        case iCloud
        /// thisDevice is the login keychain of this Mac, never synced.
        case thisDevice
    }

    /// probeAccount names an item no store ever writes, which ``probe()`` deletes.
    static let probeAccount = "entitlement-probe"

    /// service names the items of the store in the keychain.
    public let service: String
    /// scope is where the items live.
    public let scope: Scope
    /// accessGroup is the keychain group of the items of the iCloud Keychain (KeychainAccessGroup),
    /// nil for the default group of the app. The login keychain knows no group.
    public let accessGroup: String?

    public init(service: String = "com.hubloo.secrets", scope: Scope = .iCloud, accessGroup: String? = nil) {
        self.service = service
        self.scope = scope
        self.accessGroup = accessGroup
    }

    public func secret(_ key: SecretKey) async throws -> String? {
        try value(account: key.rawValue)
    }

    public func setSecret(_ value: String?, for key: SecretKey) async throws {
        try setValue(value, account: key.rawValue)
    }

    /// value returns the text of the item of account, nil when there is none.
    func value(account: String) throws -> String? {
        var query = query(account: account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
                throw SecretStoreError.unreadable
            }
            return value
        case errSecItemNotFound:
            return nil
        case _ where scope == .thisDevice && Self.isWithheld(status):
            Self.logger.warning(
                "the login keychain withholds \(account, privacy: .public) without asking: unavailable")
            return nil
        default:
            throw SecretStoreError.keychain(status)
        }
    }

    /// setValue stores value as the item of account; nil or an empty value removes the item.
    func setValue(_ value: String?, account: String) throws {
        let query = query(account: account)
        let value = value?.isEmpty == false ? value : nil
        if scope == .thisDevice {
            return try setInLoginKeychain(value, query: query)
        }
        guard let value else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw SecretStoreError.keychain(status)
            }
            return
        }
        let attributes = attributes(Data(value.utf8))
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
    }

    /// setInLoginKeychain writes or removes the item of query in the login keychain, deciding from a
    /// read first: the login keychain lets a build update the item of another build, which it then
    /// still cannot read, so a write that does not read back would pass for a success.
    private func setInLoginKeychain(_ value: String?, query: [CFString: Any]) throws {
        var read = query
        read[kSecReturnData] = true
        read[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let readStatus = SecItemCopyMatching(read as CFDictionary, &result)
        switch Self.plan(read: readStatus, removing: value == nil, unlocked: Self.isLoginKeychainUnlocked) {
        case .nothing:
            return
        case .fail(let error):
            throw error
        case .reclaim:
            if let error = Self.reclaimError(delete: SecItemDelete(query as CFDictionary), service: service) {
                throw error
            }
            if value == nil { return }
            try add(value, query: query)
        case .add:
            try add(value, query: query)
        case .update:
            let status = SecItemUpdate(query as CFDictionary, attributes(Data((value ?? "").utf8)) as CFDictionary)
            guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
        case .delete:
            let status = SecItemDelete(query as CFDictionary)
            if let error = Self.reclaimError(delete: status, service: service) { throw error }
        }
    }

    private func add(_ value: String?, query: [CFString: Any]) throws {
        let status = SecItemAdd(query.merging(attributes(Data((value ?? "").utf8))) { $1 } as CFDictionary, nil)
        if status == errSecDuplicateItem { throw SecretStoreError.ownedByAnotherBuild(service: service) }
        guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
    }

    /// LoginKeychainPlan is what a change of an item of the login keychain does, from what a read of
    /// the item answered.
    enum LoginKeychainPlan: Equatable {
        /// nothing is left to do: the item to remove is not there.
        case nothing
        /// add writes the item, which is not there.
        case add
        /// update replaces the value of the item, which this build reads.
        case update
        /// delete removes the item, which this build reads.
        case delete
        /// reclaim deletes the item of another build first, then adds the value, if any.
        case reclaim
        /// fail stops with error: the read failed for another reason.
        case fail(SecretStoreError)
    }

    /// plan is what a change does once the read of the item answered read: the item is removed when
    /// removing, written otherwise. A locked login keychain withholds the items of this build as it
    /// does those of another one, but still lets them be deleted: unlocked tells the two apart, so
    /// that a change while it is locked fails rather than deletes the secret of the user.
    static func plan(read: OSStatus, removing: Bool, unlocked: () -> Bool) -> LoginKeychainPlan {
        switch read {
        case errSecSuccess: removing ? .delete : .update
        case errSecItemNotFound: removing ? .nothing : .add
        case _ where isWithheld(read): unlocked() ? .reclaim : .fail(.keychain(errSecInteractionNotAllowed))
        default: .fail(.keychain(read))
        }
    }

    /// isLoginKeychainUnlocked tells whether the default keychain, the login keychain, is unlocked;
    /// false when it cannot tell, so that nothing is deleted on a guess. SecKeychainCopyDefault and
    /// SecKeychainGetStatus are deprecated, but no other call tells a locked keychain from an item
    /// of another build: both answer errSecAuthFailed to a read.
    static func isLoginKeychainUnlocked() -> Bool {
        #if os(macOS)
            var keychain: SecKeychain?
            guard SecKeychainCopyDefault(&keychain) == errSecSuccess, let keychain else { return false }
            var status: SecKeychainStatus = 0
            guard SecKeychainGetStatus(keychain, &status) == errSecSuccess else { return false }
            return status & SecKeychainStatus(kSecUnlockStateStatus) != 0
        #else
            return false
        #endif
    }

    /// reclaimError is the error of a delete of an item of service in the login keychain that answered
    /// status, nil when the item is gone. The item of another build refuses to be deleted
    /// (errSecInvalidOwnerEdit) or asks the user, which the queries never let it: the user removes it
    /// in Keychain Access.
    static func reclaimError(delete status: OSStatus, service: String) -> SecretStoreError? {
        switch status {
        case errSecSuccess, errSecItemNotFound: nil
        case _ where status == errSecInvalidOwnerEdit || isWithheld(status): .ownedByAnotherBuild(service: service)
        default: .keychain(status)
        }
    }

    /// isWithheld tells whether status refuses an item of the login keychain the user would have to
    /// allow, which the queries of the store never ask.
    static func isWithheld(_ status: OSStatus) -> Bool {
        status == errSecInteractionNotAllowed || status == errSecAuthFailed
    }

    /// probe tells whether the keychain of scope takes writes, without reading nor destroying
    /// anything: it deletes an item that never exists. errSecItemNotFound says it does;
    /// errSecMissingEntitlement says the app lacks the entitlement of the iCloud Keychain, which a
    /// read would not tell, since a read only finds nothing.
    public func probe() -> OSStatus {
        SecItemDelete(query(account: Self.probeAccount) as CFDictionary)
    }

    /// query finds the item of key in the keychain of scope.
    func query(_ key: SecretKey) -> [CFString: Any] {
        query(account: key.rawValue)
    }

    /// accounts returns the accounts of the items of the service in the keychain of scope.
    func accounts() throws -> [String] {
        var query = query(account: nil)
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            let items = result as? [[CFString: Any]] ?? []
            return items.compactMap { $0[kSecAttrAccount] as? String }.sorted()
        case errSecItemNotFound:
            return []
        default:
            throw SecretStoreError.keychain(status)
        }
    }

    /// query finds the item of account, or every item of the service without one, in the keychain of
    /// scope. A query on synchronizable items only matches synchronizable items, so the token of the
    /// iCloud Keychain is the one read, replaced and deleted. In the login keychain, an item another
    /// signature of the app wrote fails rather than asks the user, as an ad hoc build after a rebuild
    /// would.
    func query(account: String?) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
        ]
        if let account { query[kSecAttrAccount] = account }
        switch scope {
        case .iCloud:
            query[kSecAttrSynchronizable] = true
            query[kSecUseDataProtectionKeychain] = true
            // Named rather than left to the keychain, which would take the first group of the
            // entitlements of the app.
            if let accessGroup { query[kSecAttrAccessGroup] = accessGroup }
        case .thisDevice:
            // Deprecated for kSecUseAuthenticationContext, but an LAContext does not cover the ACL
            // prompts of the login keychain, which only this key turns into a failure.
            query[kSecUseAuthenticationUI] = kSecUseAuthenticationUIFail
        }
        return query
    }

    /// attributes are those an item is written with: its value, readable after the first unlock. The
    /// accessibility has no ThisDeviceOnly suffix, which would keep the item out of the iCloud Keychain.
    func attributes(_ value: Data) -> [CFString: Any] {
        [kSecValueData: value, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]
    }

    private static let logger = Logger(subsystem: "com.hubloo.kit", category: "secrets")
}

/// SecretStorePlace is where the secrets of the app are kept.
public enum SecretStorePlace: Sendable, Equatable {
    /// iCloud is the iCloud Keychain, synced across the devices of the user.
    case iCloud
    /// thisDevice is the login keychain of this Mac: the app lacks the entitlement of the iCloud
    /// Keychain.
    case thisDevice
    /// memory lasts one launch: no keychain takes writes, the status of the login keychain says why.
    case memory(OSStatus)
}

/// chooseSecretStore picks where the secrets go from the probes of the two keychains, each the
/// status of a delete of an item that never exists. The iCloud Keychain wins unless it says the app
/// lacks its entitlement: any other failure, as errSecInteractionNotAllowed before the first unlock,
/// passes, and choosing another keychain then would hide the secrets the user already has.
public func chooseSecretStore(iCloud: () -> OSStatus, thisDevice: () -> OSStatus) -> SecretStorePlace {
    guard iCloud() == errSecMissingEntitlement else { return .iCloud }
    let status = thisDevice()
    return status == errSecSuccess || status == errSecItemNotFound ? .thisDevice : .memory(status)
}

extension KeychainSecretStore {
    /// chosen is the store of the place ``chooseSecretStore(iCloud:thisDevice:)`` picks for service,
    /// logging a fallback. accessGroup is the group of the items of the iCloud Keychain.
    public static func chosen(service: String = "com.hubloo.secrets", accessGroup: String? = nil) -> any SecretStore {
        let iCloud = KeychainSecretStore(service: service, accessGroup: accessGroup)
        let thisDevice = KeychainSecretStore(service: service, scope: .thisDevice)
        switch chooseSecretStore(iCloud: iCloud.probe, thisDevice: thisDevice.probe) {
        case .iCloud:
            return iCloud
        case .thisDevice:
            logger.warning("no keychain entitlement: the secrets stay in the login keychain, unsynced")
            return thisDevice
        case .memory(let status):
            logger.error(
                "no keychain takes writes: the secrets last this launch only: \(SecretStoreError.keychain(status), privacy: .public)"
            )
            return InMemorySecretStore()
        }
    }
}
