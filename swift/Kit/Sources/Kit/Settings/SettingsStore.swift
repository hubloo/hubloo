import Foundation
import OSLog
import Synchronization

/// SyncStatus tells whether the settings reach the other devices of the user.
public enum SyncStatus: Sendable, Equatable {
    /// synced: the settings sync through iCloud.
    case synced
    /// pending: iCloud is available, but the settings of this device have not met those of the other
    /// devices yet; they go up once they have.
    case pending
    /// localOnly: iCloud is unavailable; the settings stay on this device until it comes back.
    case localOnly
    /// full: iCloud refused a write because the store is full; the settings stay on this device. It
    /// lasts until the next write of the settings, which iCloud refuses again if the store is still
    /// full.
    case full
}

/// SettingsStore keeps the AppSettings of the user and tells when they change.
public protocol SettingsStore: Sendable {
    /// settings returns the current settings.
    var settings: AppSettings { get }
    /// syncStatus tells whether the settings reach the other devices.
    var syncStatus: SyncStatus { get }
    /// update applies change to the current settings, stores them and returns them. It throws, and
    /// changes nothing, when a section cannot be stored. change runs under the lock of the store,
    /// which is not re-entrant: it must not read or update the store.
    @discardableResult
    func update(_ change: (inout AppSettings) -> Void) throws -> AppSettings
    /// changes yields each time the settings or the sync status change, on this device or another.
    func changes() -> AsyncStream<Void>
}

/// KeyValueSettingsStore stores the settings in a KeyValueStore, one blob per section.
///
/// It writes only the sections that changed. A change from another device replaces the sections it
/// touched and keeps the others; a change of account puts back to their defaults the sections the
/// new account has nothing for. It never writes over a section a newer app wrote.
public final class KeyValueSettingsStore: SettingsStore {
    private struct State {
        var settings: AppSettings
        var quotaExceeded = false
        /// status is the sync status the observers were last told about.
        var status: SyncStatus
        var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]
    }

    private static let logger = Logger(subsystem: "com.hubloo.kit", category: "settings")

    private let store: any KeyValueStore
    private let state: Mutex<State>
    // Written once, in init.
    private nonisolated(unsafe) var observation: KeyValueObservation?

    /// init reads the settings of store, and follows the changes other devices make to it.
    public init(store: any KeyValueStore = SyncedKeyValueStore.standard) {
        self.store = store
        store.synchronize()
        var settings = AppSettings()
        Self.read(SettingsSection.allCases, from: store, into: &settings, resettingMissing: false)
        state = Mutex(State(settings: settings, status: Self.status(of: store, quotaExceeded: false)))
        observation = store.onExternalChange { [weak self] change in self?.apply(change) }
    }

    deinit {
        observation?.cancel()
        for continuation in state.withLock({ Array($0.continuations.values) }) { continuation.finish() }
    }

    public var settings: AppSettings { state.withLock { $0.settings } }

    public var syncStatus: SyncStatus {
        Self.status(of: store, quotaExceeded: state.withLock { $0.quotaExceeded })
    }

    private static func status(of store: any KeyValueStore, quotaExceeded: Bool) -> SyncStatus {
        if quotaExceeded { return .full }
        guard store.isSyncing else { return .localOnly }
        return store.isWaitingForFirstSync ? .pending : .synced
    }

    @discardableResult
    public func update(_ change: (inout AppSettings) -> Void) throws -> AppSettings {
        try state.withLock { state in
            var next = state.settings
            change(&next)
            next.order = next.order.pruned()
            var blobs: [(SettingsSection, Data)] = []
            for section in SettingsSection.allCases {
                let blob = try SettingsCodec.encode(section, of: next)
                guard blob != (try? SettingsCodec.encode(section, of: state.settings)) else { continue }
                guard blob.count <= SettingsSection.maximumSize else {
                    throw SettingsError.sectionTooLarge(section, bytes: blob.count)
                }
                if let stored = store.data(forKey: section.key), let version = SettingsCodec.version(of: stored),
                    version > AppSettings.schemaVersion
                {
                    throw SettingsError.newerSchema(section, version: version)
                }
                blobs.append((section, blob))
            }
            guard !blobs.isEmpty else { return state.settings }
            for (section, blob) in blobs { store.set(blob, forKey: section.key) }
            state.settings = next
            state.quotaExceeded = false
            state.status = Self.status(of: store, quotaExceeded: false)
            Self.notify(state)
            return next
        }
    }

    public func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        state.withLock { $0.continuations[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { _ = $0.continuations.removeValue(forKey: id) }
        }
        return stream
    }

    private func apply(_ change: KeyValueChange) {
        state.withLock { state in
            let settings = state.settings
            switch change {
            case .quotaViolation:
                Self.logger.error("the key-value store is full: the settings are no longer synced")
                state.quotaExceeded = true
            case .all:
                Self.read(SettingsSection.allCases, from: store, into: &state.settings, resettingMissing: true)
            case .keys(let keys), .initialSync(let keys):
                let sections = keys.compactMap(SettingsSection.init(key:))
                Self.read(sections, from: store, into: &state.settings, resettingMissing: false)
            }
            let status = Self.status(of: store, quotaExceeded: state.quotaExceeded)
            if state.settings != settings || state.status != status {
                state.status = status
                Self.notify(state)
            }
        }
    }

    private static func notify(_ state: State) {
        for continuation in state.continuations.values { continuation.yield() }
    }

    private static func read(
        _ sections: [SettingsSection], from store: any KeyValueStore, into settings: inout AppSettings,
        resettingMissing: Bool
    ) {
        for section in sections {
            guard let data = store.data(forKey: section.key) else {
                if resettingMissing { SettingsCodec.reset(section, in: &settings) }
                continue
            }
            do {
                try SettingsCodec.decode(section, from: data, into: &settings)
            } catch {
                logger.error("cannot read the settings section \(section.rawValue, privacy: .public): \(error)")
            }
        }
    }
}
