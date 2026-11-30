import Foundation
import Observation

/// SettingsModel shows the settings to the interface, on the main actor, and saves what it changes.
/// The store stays the source of truth: the model mirrors it.
@MainActor @Observable
public final class SettingsModel {
    /// settings are the current settings; change them with update(_:).
    public private(set) var settings: AppSettings
    /// syncStatus tells whether the settings reach the other devices.
    public private(set) var syncStatus: SyncStatus

    @ObservationIgnored private let store: any SettingsStore

    public init(store: any SettingsStore) {
        self.store = store
        settings = store.settings
        syncStatus = store.syncStatus
    }

    /// update applies change to the settings of the store and saves them; it throws, and changes
    /// nothing, when they cannot be saved.
    public func update(_ change: (inout AppSettings) -> Void) throws {
        settings = try store.update(change)
    }

    /// observe reads the store, then follows its changes until the task that runs it is cancelled.
    public func observe() async {
        let changes = store.changes()
        refresh()
        for await _ in changes { refresh() }
    }

    private func refresh() {
        settings = store.settings
        syncStatus = store.syncStatus
    }
}
