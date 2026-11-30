import Foundation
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

/// InMemorySecretStore is a SecretStore that forgets everything when the process ends, for tests and
/// previews.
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

    public var description: String {
        switch self {
        case .keychain(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
            return "keychain error \(status): \(message)"
        case .unreadable:
            return "the stored secret is unreadable"
        }
    }
}

/// KeychainSecretStore keeps the secrets in the iCloud Keychain, synced across the devices of the user
/// and readable once the device has been unlocked after it started, so a session can start while the
/// screen is locked.
public struct KeychainSecretStore: SecretStore {
    /// service names the items of the store in the keychain.
    public let service: String

    public init(service: String = "com.hubloo.secrets") {
        self.service = service
    }

    public func secret(_ key: SecretKey) async throws -> String? {
        var query = baseQuery(key)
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
        default:
            throw SecretStoreError.keychain(status)
        }
    }

    public func setSecret(_ value: String?, for key: SecretKey) async throws {
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(baseQuery(key) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw SecretStoreError.keychain(status)
            }
            return
        }
        let attributes: [CFString: Any] = [
            kSecValueData: Data(value.utf8),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(baseQuery(key) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(baseQuery(key).merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
    }

    private func baseQuery(_ key: SecretKey) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key.rawValue,
            kSecAttrSynchronizable: true,
            kSecUseDataProtectionKeychain: true,
        ]
    }
}
