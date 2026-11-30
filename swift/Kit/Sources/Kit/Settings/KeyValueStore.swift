import Foundation
import Synchronization

/// KeyValueChange is what another device changed in a KeyValueStore.
public enum KeyValueChange: Sendable, Equatable {
    /// keys changed on another device.
    case keys(Set<String>)
    /// initialSync brought keys with the first download from iCloud, after a launch or an account
    /// change: the store now holds what the other devices wrote.
    case initialSync(Set<String>)
    /// everything may have changed: the account of the device changed.
    case all
    /// the store is full: the last write was refused.
    case quotaViolation
}

/// KeyValueStore is a small store of blobs by key, possibly synced across the devices of the user.
public protocol KeyValueStore: AnyObject, Sendable {
    /// isSyncing tells whether the store syncs with the other devices right now.
    var isSyncing: Bool { get }
    /// isWaitingForFirstSync tells whether the store syncs, but has not yet met the values of the
    /// other devices.
    var isWaitingForFirstSync: Bool { get }
    /// data returns the blob of key, nil when there is none.
    func data(forKey key: String) -> Data?
    /// set stores data under key.
    func set(_ data: Data, forKey key: String)
    /// remove forgets the blob of key.
    func remove(forKey key: String)
    /// synchronize asks the store to exchange its changes with the other devices.
    func synchronize()
    /// onExternalChange calls handler each time another device changes the store, until the
    /// observation it returns is cancelled.
    func onExternalChange(_ handler: @escaping @Sendable (KeyValueChange) -> Void) -> KeyValueObservation
}

extension KeyValueStore {
    public var isWaitingForFirstSync: Bool { false }
}

/// KeyValueObservation stops calling a handler of onExternalChange once cancelled.
public final class KeyValueObservation: Sendable {
    private let cancellation: Mutex<(@Sendable () -> Void)?>

    public init(cancel: @escaping @Sendable () -> Void) {
        cancellation = Mutex(cancel)
    }

    /// cancel stops the observation; cancelling twice does nothing.
    public func cancel() {
        cancellation.withLock { cancel in
            let action = cancel
            cancel = nil
            return action
        }?()
    }
}

/// ExternalChangeHandlers keeps the handlers of onExternalChange of a store.
final class ExternalChangeHandlers: Sendable {
    private let handlers = Mutex<[UUID: @Sendable (KeyValueChange) -> Void]>([:])

    func add(_ handler: @escaping @Sendable (KeyValueChange) -> Void) -> KeyValueObservation {
        let id = UUID()
        handlers.withLock { $0[id] = handler }
        return KeyValueObservation { [weak self] in
            _ = self?.handlers.withLock { $0.removeValue(forKey: id) }
        }
    }

    func notify(_ change: KeyValueChange) {
        for handler in handlers.withLock({ Array($0.values) }) { handler(change) }
    }
}

/// UbiquitousKeyValueStore is the iCloud key-value store, synced across the devices of the user. The
/// app needs the com.apple.developer.ubiquity-kvstore-identifier entitlement.
public final class UbiquitousKeyValueStore: KeyValueStore {
    // NSUbiquitousKeyValueStore is documented as thread-safe.
    private nonisolated(unsafe) let store: NSUbiquitousKeyValueStore
    private let handlers = ExternalChangeHandlers()
    // Written once, in init.
    private nonisolated(unsafe) var observer: (any NSObjectProtocol)?

    public init(store: NSUbiquitousKeyValueStore = .default) {
        self.store = store
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: nil
        ) { [handlers] notification in
            handlers.notify(Self.change(from: notification.userInfo ?? [:]))
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    public var isSyncing: Bool { true }

    public func data(forKey key: String) -> Data? { store.data(forKey: key) }

    public func set(_ data: Data, forKey key: String) { store.set(data, forKey: key) }

    public func remove(forKey key: String) { store.removeObject(forKey: key) }

    public func synchronize() { store.synchronize() }

    public func onExternalChange(_ handler: @escaping @Sendable (KeyValueChange) -> Void) -> KeyValueObservation {
        handlers.add(handler)
    }

    static func change(from userInfo: [AnyHashable: Any]) -> KeyValueChange {
        let reason = userInfo[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
        let keys = userInfo[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
        switch reason {
        case NSUbiquitousKeyValueStoreQuotaViolationChange: return .quotaViolation
        case NSUbiquitousKeyValueStoreAccountChange: return .all
        case NSUbiquitousKeyValueStoreInitialSyncChange: return .initialSync(Set(keys))
        default: return .keys(Set(keys))
        }
    }
}

/// LocalKeyValueStore keeps the blobs in the user defaults of this device only.
public final class LocalKeyValueStore: KeyValueStore {
    // UserDefaults is documented as thread-safe.
    private nonisolated(unsafe) let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isSyncing: Bool { false }

    public func data(forKey key: String) -> Data? { defaults.data(forKey: key) }

    public func set(_ data: Data, forKey key: String) { defaults.set(data, forKey: key) }

    public func remove(forKey key: String) { defaults.removeObject(forKey: key) }

    public func synchronize() {}

    public func onExternalChange(_ handler: @escaping @Sendable (KeyValueChange) -> Void) -> KeyValueObservation {
        KeyValueObservation {}
    }
}

/// SyncedKeyValueStore syncs keys through iCloud when it is available and falls back to this device
/// when it is not: it writes to both, and reads iCloud first.
///
/// It remembers on the device whether its values have joined those of iCloud. When iCloud comes back
/// after an absence, the values written meanwhile wait for the first change iCloud downloads, so they
/// never go up before the values of the other devices are known; then they go up, unless iCloud
/// already holds a value for their key. iCloud sends no change when no other device wrote anything,
/// so a device still waiting at a later launch, an hour or more after the wait began, stops waiting and
/// sends its values up the same way.
/// Signing out of iCloud keeps the values on the device. When the account changes from one to
/// another, the device drops the values of the previous account and keeps those of the new one.
public final class SyncedKeyValueStore: KeyValueStore {
    static let joinedKey = "hubloo.sync.joined"
    static let waitingKey = "hubloo.sync.waiting-since"
    /// minimumWait is how long a device waits for the first sync before it sends its values up anyway.
    static let minimumWait: TimeInterval = 60 * 60

    private let cloud: any KeyValueStore
    private let local: any KeyValueStore
    private let keys: [String]
    private let isCloudAvailable: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    private let handlers = ExternalChangeHandlers()
    private let lock = Mutex(())
    /// waitingAtLaunch is the start of a wait for the first sync that began before this launch.
    private let waitingAtLaunch: Data?
    // Written once, in init.
    private nonisolated(unsafe) var observation: KeyValueObservation?

    /// init syncs keys through cloud while isCloudAvailable answers true; now tells the time.
    public init(
        cloud: any KeyValueStore, local: any KeyValueStore, keys: [String],
        now: @escaping @Sendable () -> Date = Date.init,
        isCloudAvailable: @escaping @Sendable () -> Bool
    ) {
        self.now = now
        self.cloud = cloud
        self.local = local
        self.keys = keys
        self.isCloudAvailable = isCloudAvailable
        waitingAtLaunch = local.data(forKey: Self.waitingKey)
        observation = cloud.onExternalChange { [weak self] change in self?.receive(change) }
    }

    deinit {
        observation?.cancel()
    }

    /// standard syncs the settings through the iCloud account of the device, with the user defaults as
    /// the fallback.
    public static let standard = SyncedKeyValueStore(
        cloud: UbiquitousKeyValueStore(), local: LocalKeyValueStore(), keys: SettingsSection.allCases.map(\.key),
        isCloudAvailable: { FileManager.default.ubiquityIdentityToken != nil })

    public var isSyncing: Bool { isCloudAvailable() }

    public var isWaitingForFirstSync: Bool { isCloudAvailable() && lock.withLock { _ in !isJoined } }

    public func data(forKey key: String) -> Data? {
        if isCloudAvailable(), let data = cloud.data(forKey: key) { return data }
        return local.data(forKey: key)
    }

    public func set(_ data: Data, forKey key: String) {
        local.set(data, forKey: key)
        if isCloudAvailable() { cloud.set(data, forKey: key) }
    }

    public func remove(forKey key: String) {
        local.remove(forKey: key)
        if isCloudAvailable() { cloud.remove(forKey: key) }
    }

    public func synchronize() {
        guard isCloudAvailable() else {
            lock.withLock { _ in leave() }
            return
        }
        lock.withLock { _ in
            guard !isJoined else { return }
            if let waitingAtLaunch, local.data(forKey: Self.waitingKey) == waitingAtLaunch,
                hasWaitedLongEnough(since: waitingAtLaunch)
            {
                pushLocalValues()
                join()
            } else {
                startWaiting()
            }
        }
        cloud.synchronize()
    }

    public func onExternalChange(_ handler: @escaping @Sendable (KeyValueChange) -> Void) -> KeyValueObservation {
        handlers.add(handler)
    }

    private func receive(_ change: KeyValueChange) {
        lock.withLock { _ in
            switch change {
            case .keys(let keys), .initialSync(let keys):
                for key in keys {
                    if let data = cloud.data(forKey: key) { local.set(data, forKey: key) }
                }
                if isCloudAvailable(), !isJoined {
                    pushLocalValues()
                    join()
                }
            case .all:
                if !isCloudAvailable() {
                    leave()
                } else if isJoined {
                    pullCloudValues()
                } else if local.data(forKey: Self.waitingKey) != nil {
                    pullCloudValues()
                    join()
                } else {
                    startWaiting()
                }
            case .quotaViolation:
                break
            }
        }
        handlers.notify(change)
    }

    private var isJoined: Bool { local.data(forKey: Self.joinedKey) == Data([1]) }

    /// join records that the values of the device have met those of iCloud.
    private func join() {
        local.set(Data([1]), forKey: Self.joinedKey)
        local.remove(forKey: Self.waitingKey)
    }

    /// leave records that iCloud is gone; the values of the device stay.
    private func leave() {
        local.set(Data([0]), forKey: Self.joinedKey)
        local.remove(forKey: Self.waitingKey)
    }

    /// startWaiting records when iCloud became available while the device had not joined it, once.
    private func startWaiting() {
        guard local.data(forKey: Self.waitingKey) == nil else { return }
        local.set(Data(String(now().timeIntervalSince1970).utf8), forKey: Self.waitingKey)
    }

    /// hasWaitedLongEnough tells whether the wait marker records a start minimumWait ago or more. A
    /// marker it cannot read counts as expired, so it never holds the device back for good.
    private func hasWaitedLongEnough(since marker: Data) -> Bool {
        guard let since = Self.date(from: marker) else { return true }
        return now().timeIntervalSince(since) >= Self.minimumWait
    }

    private static func date(from marker: Data) -> Date? {
        String(bytes: marker, encoding: .utf8).flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
    }

    private func pushLocalValues() {
        for key in keys where cloud.data(forKey: key) == nil {
            if let data = local.data(forKey: key) { cloud.set(data, forKey: key) }
        }
    }

    private func pullCloudValues() {
        for key in keys {
            if let data = cloud.data(forKey: key) { local.set(data, forKey: key) } else { local.remove(forKey: key) }
        }
    }
}
