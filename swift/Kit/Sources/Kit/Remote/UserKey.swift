import Foundation
import OSLog
import Synchronization

/// UserKey keeps the key of the person, the one key every device of theirs signs with on the remote
/// machines (docs/remote.md). It may hold others: during a change of key, the old key, which a machine
/// the change has not reached knows alone; and a key another device made before the keychain synced
/// the first one. The transports try every key held.
public protocol UserKey: Sendable {
    /// key returns the key of the person, made and kept the first time it is asked for.
    func key() async throws -> PersonKey
    /// existingKey returns the key of the person, nil while none was made.
    func existingKey() async throws -> PersonKey?
    /// previousKey returns the key a change of key replaced, nil outside a change.
    func previousKey() async throws -> PersonKey?
    /// heldKeys returns every key held: the key of the person first, then the key a change of key
    /// replaced, then any other; empty while none was made.
    func heldKeys() async throws -> [PersonKey]
    /// replaceKey starts a change of key: it makes a new key, the key of the person from now on, and
    /// keeps the old one as the previous key. During a change it makes nothing and returns the keys of
    /// that change, so a change that did not reach every machine goes on where it stopped. It throws
    /// RemoteMachineError.noPersonKey when the person has no key to change.
    func replaceKey() async throws -> (old: PersonKey, new: PersonKey)
    /// forgetKeys forgets keys, once every machine moved off them, and leaves any other key held: one
    /// another device made meanwhile serves machines a change of key has not reached yet.
    func forgetKeys(_ keys: [PersonKey]) async throws
}

/// InMemoryUserKey keeps the keys in memory, for the tests, the previews and a scratch instance of the
/// app.
public actor InMemoryUserKey: UserKey {
    private var current: PersonKey?
    private var previous: PersonKey?
    private var others: [PersonKey]

    public init() {
        others = []
    }

    init(current: PersonKey?, previous: PersonKey? = nil, others: [PersonKey] = []) {
        self.current = current
        self.previous = previous
        self.others = others
    }

    public func key() -> PersonKey {
        if let current { return current }
        let key = PersonKey.generate()
        current = key
        return key
    }

    public func existingKey() -> PersonKey? { current }

    public func previousKey() -> PersonKey? { previous }

    public func heldKeys() -> [PersonKey] {
        guard let current else { return [] }
        var keys = [current]
        if let previous, previous != current { keys.append(previous) }
        return keys + others.filter { !keys.contains($0) }
    }

    public func replaceKey() throws -> (old: PersonKey, new: PersonKey) {
        guard let current else { throw RemoteMachineError.noPersonKey }
        if let previous { return (previous, current) }
        let new = PersonKey.generate()
        previous = current
        self.current = new
        return (current, new)
    }

    public func forgetKeys(_ keys: [PersonKey]) {
        if let previous, keys.contains(previous) { self.previous = nil }
        others.removeAll { keys.contains($0) }
    }

    /// hold holds key besides the others, as a key another device made and the keychain synced.
    func hold(_ key: PersonKey) {
        others.append(key)
    }
}

/// KeychainUserKey keeps the keys in the keychain: in the app, the iCloud Keychain, synchronizable,
/// under a service of its own, so that removing the secrets of the app never removes the key that
/// opens the machines. Each key is an item of its own, named after its key id and holding its private
/// scalar in base64, and two items name the key of the person and the previous one: two devices that
/// each made a key before the keychain synced end up holding both, rather than one overwriting the
/// other and losing the machines paired with it.
///
/// A key is made only where it lasts: in memory, as ``chosen(accessGroup:)`` falls back to when no
/// keychain takes writes, making one throws RemoteMachineError.keyNotKept, since a pairing would
/// use up its code for a key gone at the next launch.
public actor KeychainUserKey: UserKey {
    /// service names the items of the keys in the keychain.
    public static let service = "com.hubloo.keys"

    /// place is where the keys are kept.
    public nonisolated let place: SecretStorePlace
    private let items: any KeyItems

    init(items: any KeyItems, place: SecretStorePlace) {
        self.items = items
        self.place = place
    }

    /// chosen is the store of the keys in the keychain ``chooseSecretStore(iCloud:thisDevice:)`` picks
    /// for service: the iCloud Keychain in accessGroup, the login keychain of this Mac for an app
    /// without the entitlement of the iCloud Keychain, or memory, where no key is made. It probes the
    /// keychains, which blocks: call it off the main actor.
    public static func chosen(accessGroup: String?) -> KeychainUserKey {
        let iCloud = KeychainSecretStore(service: service, accessGroup: accessGroup)
        let thisDevice = KeychainSecretStore(service: service, scope: .thisDevice)
        let place = chooseSecretStore(iCloud: iCloud.probe, thisDevice: thisDevice.probe)
        switch place {
        case .iCloud:
            return KeychainUserKey(items: iCloud, place: place)
        case .thisDevice:
            logger.warning("no keychain entitlement: the key of the person stays in the login keychain, unsynced")
            return KeychainUserKey(items: thisDevice, place: place)
        case .memory(let status):
            logger.error(
                "no keychain takes writes: no key of the person is made: \(SecretStoreError.keychain(status), privacy: .public)"
            )
            return KeychainUserKey(items: MemoryKeyItems(), place: place)
        }
    }

    public func key() throws -> PersonKey {
        if let key = try held().current { return key }
        let key = try make()
        try items.setValue(key.keyID, account: Account.current)
        return key
    }

    public func existingKey() throws -> PersonKey? {
        try held().current
    }

    public func previousKey() throws -> PersonKey? {
        try held().previous
    }

    public func heldKeys() throws -> [PersonKey] {
        try held().ordered
    }

    public func replaceKey() throws -> (old: PersonKey, new: PersonKey) {
        let held = try held()
        guard let current = held.current else { throw RemoteMachineError.noPersonKey }
        if let previous = held.previous { return (previous, current) }
        let new = try make()
        // The old key is named first: an interruption between the two writes leaves the previous key
        // the current one, which reads as no change.
        try items.setValue(current.keyID, account: Account.previous)
        try items.setValue(new.keyID, account: Account.current)
        return (current, new)
    }

    public func forgetKeys(_ keys: [PersonKey]) throws {
        if let previous = try items.value(account: Account.previous), keys.contains(where: { $0.keyID == previous }) {
            try items.setValue(nil, account: Account.previous)
        }
        for key in keys { try items.setValue(nil, account: Account.key(key.keyID)) }
    }

    /// make makes a new key and keeps it, unless the keys live in memory.
    private func make() throws -> PersonKey {
        if case .memory = place { throw RemoteMachineError.keyNotKept }
        let key = PersonKey.generate()
        try items.setValue(key.rawRepresentation.base64EncodedString(), account: Account.key(key.keyID))
        return key
    }

    /// held reads the keys held and the items that name two of them, each item once. An item it cannot
    /// read is left out: one another build of the app wrote in the login keychain, or one that is not a
    /// key of its name.
    private func held() throws -> HeldKeys {
        var held = HeldKeys()
        for account in try items.accounts() {
            guard let text = try items.value(account: account) else { continue }
            switch account {
            case Account.current:
                held.currentName = text
            case Account.previous:
                held.previousName = text
            case _ where account.hasPrefix(Account.keyPrefix):
                guard let raw = Data(base64Encoded: text), let key = try? PersonKey(rawRepresentation: raw),
                    Account.key(key.keyID) == account
                else { continue }
                held.keys[key.keyID] = key
            default:
                continue
            }
        }
        return held
    }

    /// HeldKeys is what the keychain holds of the keys at one read.
    private struct HeldKeys {
        var keys: [String: PersonKey] = [:]
        var currentName: String?
        var previousName: String?

        /// current is the key of the person: the key its item names, else, while that item has not
        /// synced or names a key that has not, the held key of the smallest key id; nil when none is
        /// held.
        var current: PersonKey? {
            currentName.flatMap { keys[$0] } ?? keys.values.min { $0.keyID < $1.keyID }
        }

        /// previous is the key a change of key replaced, nil outside a change, or when it is the current
        /// one: a change cut short between its two writes.
        var previous: PersonKey? {
            guard let key = previousName.flatMap({ keys[$0] }), key != current else { return nil }
            return key
        }

        /// ordered is every key held: the current one, the previous one, then the others by key id.
        var ordered: [PersonKey] {
            guard let current else { return [] }
            var ordered = [current]
            if let previous { ordered.append(previous) }
            return ordered + keys.values.filter { !ordered.contains($0) }.sorted { $0.keyID < $1.keyID }
        }
    }

    /// Account names the items of the keys.
    private enum Account {
        static let keyPrefix = "person-key."
        static let current = "current-person-key"
        static let previous = "previous-person-key"

        static func key(_ keyID: String) -> String { keyPrefix + keyID }
    }

    private static let logger = Logger(subsystem: "com.hubloo.kit", category: "secrets")
}

/// KeyItems keeps the items of the keys of the person: text by account.
protocol KeyItems: Sendable {
    /// value returns the text of the item of account, nil when there is none.
    func value(account: String) throws -> String?
    /// setValue stores value as the item of account; nil removes the item.
    func setValue(_ value: String?, account: String) throws
    /// accounts returns the accounts of the items.
    func accounts() throws -> [String]
}

extension KeychainSecretStore: KeyItems {}

/// MemoryKeyItems keeps the items in memory.
final class MemoryKeyItems: KeyItems {
    private let items: Mutex<[String: String]>

    init(_ items: [String: String] = [:]) {
        self.items = Mutex(items)
    }

    func value(account: String) -> String? { items.withLock { $0[account] } }

    func setValue(_ value: String?, account: String) {
        items.withLock { $0[account] = value?.isEmpty == false ? value : nil }
    }

    func accounts() -> [String] { items.withLock { $0.keys.sorted() } }
}
