import Foundation
import Testing

@testable import Kit

private func nextChange(_ changes: AsyncStream<Void>) async -> Bool {
    var iterator = changes.makeAsyncIterator()
    return await iterator.next() != nil
}

@Suite struct KeyValueSettingsStoreTests {
    @Test func startsFromTheDefaults() {
        let backing = InMemoryKeyValueStore()
        let store = KeyValueSettingsStore(store: backing)
        #expect(store.settings == AppSettings())
        #expect(backing.synchronizeCount == 1)
    }

    @Test func readsWhatAnotherStoreSaved() throws {
        let backing = InMemoryKeyValueStore()
        try KeyValueSettingsStore(store: backing).update { $0 = sampleSettings() }
        #expect(KeyValueSettingsStore(store: backing).settings == sampleSettings())
    }

    @Test func writesOnlyTheSectionsThatChanged() throws {
        let backing = InMemoryKeyValueStore()
        let store = KeyValueSettingsStore(store: backing)
        try store.update { $0.appearance.animations = false }
        try store.update { $0.order.sessions = ["ses_1"] }
        let unchanged = try store.update { $0.order.sessions = ["ses_1"] }
        #expect(backing.writtenKeys == [SettingsSection.appearance.key, SettingsSection.order.key])
        #expect(unchanged == store.settings)
    }

    @Test func refusesASectionTooLargeAndWritesNothing() {
        let backing = InMemoryKeyValueStore()
        let store = KeyValueSettingsStore(store: backing)
        #expect(throws: SettingsError.self) {
            try store.update {
                $0.profile.firstName = "Alex"
                $0.order.projects = Array(repeating: "prj_0123456789", count: SettingsSection.maximumSize / 10)
            }
        }
        #expect(backing.writtenKeys.isEmpty)
        #expect(store.settings == AppSettings())
    }

    @Test func prunesTheOrderOfTheSessions() throws {
        let store = KeyValueSettingsStore(store: InMemoryKeyValueStore())
        let settings = try store.update {
            $0.order.sessions = (0...ManualOrder.maximumSessions).map { "ses_\($0)" }
        }
        #expect(settings.order.sessions.count == ManualOrder.maximumSessions)
        #expect(store.settings.order.sessions.first == "ses_0")
    }

    @Test func skipsAnUnreadableSection() {
        let backing = InMemoryKeyValueStore()
        backing.set(blob("broken"), forKey: SettingsSection.profile.key)
        backing.set(blob(#"{"version":1,"value":{"theme":"dark"}}"#), forKey: SettingsSection.appearance.key)
        let settings = KeyValueSettingsStore(store: backing).settings
        #expect(settings.profile == Profile())
        #expect(settings.appearance.theme == .dark)
    }

    @Test func neverWritesOverASectionOfANewerSchema() throws {
        let backing = InMemoryKeyValueStore()
        let newer = blob(#"{"version":99,"value":{"theme":"dark","sparkles":true}}"#)
        backing.set(newer, forKey: SettingsSection.appearance.key)
        let store = KeyValueSettingsStore(store: backing)
        #expect(store.settings.appearance.theme == .dark)

        #expect(throws: SettingsError.newerSchema(.appearance, version: 99)) {
            try store.update {
                $0.appearance.theme = .light
                $0.profile.firstName = "Alex"
            }
        }
        #expect(backing.data(forKey: SettingsSection.appearance.key) == newer)
        #expect(store.settings.profile.firstName.isEmpty)

        try store.update { $0.profile.firstName = "Alex" }
        #expect(store.settings.profile.firstName == "Alex")
        #expect(backing.data(forKey: SettingsSection.appearance.key) == newer)
    }

    @Test func mergesTheSectionsAnotherDeviceChanged() async throws {
        let backing = InMemoryKeyValueStore()
        let store = KeyValueSettingsStore(store: backing)
        try store.update { $0.profile.firstName = "Alex" }

        let changes = store.changes()
        var remote = AppSettings()
        remote.appearance.theme = .light
        remote.profile.firstName = "Remote"
        backing.receive([
            SettingsSection.appearance.key: try SettingsCodec.encode(.appearance, of: remote),
            "someone.else": blob("{}"),
        ])

        #expect(await nextChange(changes))
        #expect(store.settings.appearance.theme == .light)
        #expect(store.settings.profile.firstName == "Alex")
    }

    @Test func keepsTheChangeOfAnotherDeviceWhenItUpdatesAnotherSection() throws {
        let backing = InMemoryKeyValueStore()
        let store = KeyValueSettingsStore(store: backing)
        var remote = AppSettings()
        remote.appearance.theme = .dark
        backing.receive([SettingsSection.appearance.key: try SettingsCodec.encode(.appearance, of: remote)])

        let settings = try store.update { $0.profile.firstName = "Alex" }
        #expect(settings.appearance.theme == .dark)
        #expect(settings.profile.firstName == "Alex")
    }

    @Test func resetsWhatTheNewAccountHasNothingForWhenTheAccountChanges() async throws {
        let backing = InMemoryKeyValueStore()
        let store = KeyValueSettingsStore(store: backing)
        try store.update { $0 = sampleSettings() }

        let changes = store.changes()
        var other = AppSettings()
        other.profile.firstName = "Other"
        backing.switchAccount(to: [SettingsSection.profile.key: try SettingsCodec.encode(.profile, of: other)])

        #expect(await nextChange(changes))
        var expected = AppSettings()
        expected.profile.firstName = "Other"
        #expect(store.settings == expected)
    }

    @Test func reportsTheStatusOfTheSync() throws {
        let backing = InMemoryKeyValueStore()
        let store = KeyValueSettingsStore(store: backing)
        #expect(store.syncStatus == .synced)

        backing.receive([:], change: .quotaViolation)
        #expect(store.syncStatus == .full)

        backing.receive([SettingsSection.order.key: try SettingsCodec.encode(.order, of: sampleSettings())])
        backing.receive([:], change: .initialSync([SettingsSection.profile.key]))
        #expect(store.syncStatus == .full)

        try store.update { $0.order = ManualOrder() }
        #expect(store.syncStatus == .synced)

        #expect(KeyValueSettingsStore(store: InMemoryKeyValueStore(isSyncing: false)).syncStatus == .localOnly)
    }

    @Test func reportsThatItWaitsForTheFirstSync() async {
        let cloud = InMemoryKeyValueStore()
        let synced = SyncedKeyValueStore(cloud: cloud, local: InMemoryKeyValueStore(), keys: []) { true }
        let store = KeyValueSettingsStore(store: synced)
        #expect(store.syncStatus == .pending)
        let changes = store.changes()
        cloud.receive([:], change: .initialSync([]))
        #expect(store.syncStatus == .synced)
        #expect(await nextChange(changes))
    }

    @Test func readsTheFirstSyncOfAnotherDevice() async throws {
        let backing = InMemoryKeyValueStore()
        let store = KeyValueSettingsStore(store: backing)
        let changes = store.changes()
        backing.receive(
            [SettingsSection.profile.key: try SettingsCodec.encode(.profile, of: sampleSettings())],
            change: .initialSync([SettingsSection.profile.key]))
        #expect(await nextChange(changes))
        #expect(store.settings.profile == sampleSettings().profile)
    }

    @Test func ignoresTheKeysOfOthers() async throws {
        let backing = InMemoryKeyValueStore()
        let store = KeyValueSettingsStore(store: backing)
        let changes = store.changes()
        backing.receive(["someone.else": blob("{}")])
        try store.update { $0.order = sampleSettings().order }
        #expect(await nextChange(changes))
        #expect(store.settings.order == sampleSettings().order)
    }

    @Test func endsItsChangesWhenItGoes() async {
        var store: KeyValueSettingsStore? = KeyValueSettingsStore(store: InMemoryKeyValueStore())
        let changes = store?.changes()
        store = nil
        #expect(store == nil)
        #expect(await changes?.first { _ in true } == nil)
    }
}

@MainActor @Suite struct SettingsModelTests {
    @Test func savesWhatItUpdates() throws {
        let backing = InMemoryKeyValueStore()
        let model = SettingsModel(store: KeyValueSettingsStore(store: backing))
        try model.update { $0.sessions.soundAtEnd = true }
        #expect(model.settings.sessions.soundAtEnd)
        #expect(KeyValueSettingsStore(store: backing).settings.sessions.soundAtEnd)
    }

    @Test func keepsItsSettingsWhenTheyCannotBeSaved() {
        let model = SettingsModel(store: KeyValueSettingsStore(store: InMemoryKeyValueStore()))
        #expect(throws: SettingsError.self) {
            try model.update {
                $0.order.projects = Array(repeating: "prj_0123456789", count: SettingsSection.maximumSize / 10)
            }
        }
        #expect(model.settings == AppSettings())
    }

    @Test func keepsTheChangeOfAnotherDeviceItHasNotSeenYet() throws {
        let backing = InMemoryKeyValueStore()
        let model = SettingsModel(store: KeyValueSettingsStore(store: backing))
        var remote = AppSettings()
        remote.appearance.theme = .dark
        backing.receive([SettingsSection.appearance.key: try SettingsCodec.encode(.appearance, of: remote)])

        try model.update { $0.profile.firstName = "Alex" }
        #expect(model.settings.appearance.theme == .dark)
        #expect(model.settings.profile.firstName == "Alex")
    }

    @Test func followsTheChangesOfOtherDevices() async throws {
        let backing = InMemoryKeyValueStore()
        let model = SettingsModel(store: KeyValueSettingsStore(store: backing))
        let observing = Task { await model.observe() }
        defer { observing.cancel() }

        var remote = AppSettings()
        remote.appearance.chatTextSize = .small
        backing.receive([SettingsSection.appearance.key: try SettingsCodec.encode(.appearance, of: remote)])
        backing.receive([:], change: .quotaViolation)
        for _ in 0..<10_000 where model.syncStatus != .full { await Task.yield() }
        #expect(model.settings == remote)
        #expect(model.syncStatus == .full)
    }
}
