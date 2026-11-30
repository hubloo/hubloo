import Foundation
import Synchronization
import Testing

@testable import Kit

/// runKeyValueStoreContract checks what every KeyValueStore must do.
func runKeyValueStoreContract(_ store: some KeyValueStore) {
    #expect(store.data(forKey: "contract.missing") == nil)
    store.set(Data("one".utf8), forKey: "contract.key")
    #expect(store.data(forKey: "contract.key") == Data("one".utf8))
    store.set(Data("two".utf8), forKey: "contract.key")
    #expect(store.data(forKey: "contract.key") == Data("two".utf8))
    store.remove(forKey: "contract.key")
    #expect(store.data(forKey: "contract.key") == nil)
    store.remove(forKey: "contract.key")
    store.synchronize()
    store.onExternalChange { _ in }.cancel()
}

private func temporaryDefaults() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: "com.hubloo.tests.\(UUID().uuidString)"))
}

private let keys = ["k", "other"]

private final class Availability: Sendable {
    private let value: Mutex<Bool>
    init(_ isAvailable: Bool) { value = Mutex(isAvailable) }
    var isAvailable: Bool {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

private final class Received: Sendable {
    private let changes = Mutex<[KeyValueChange]>([])
    var all: [KeyValueChange] { changes.withLock { $0 } }
    func append(_ change: KeyValueChange) { changes.withLock { $0.append(change) } }
}

private final class Clock: Sendable {
    private let date = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { date.withLock { $0 } }
    func advance(by interval: TimeInterval) { date.withLock { $0 += interval } }
}

private func synced(
    cloud: InMemoryKeyValueStore, local: InMemoryKeyValueStore, availability: Availability = Availability(true),
    clock: Clock = Clock()
) -> SyncedKeyValueStore {
    SyncedKeyValueStore(
        cloud: cloud, local: local, keys: keys, now: { clock.now }, isCloudAvailable: { availability.isAvailable })
}

@Suite struct KeyValueStoreTests {
    @Test func inMemoryKeepsTheContract() {
        runKeyValueStoreContract(InMemoryKeyValueStore())
    }

    @Test func localKeepsTheContract() throws {
        let store = LocalKeyValueStore(defaults: try temporaryDefaults())
        runKeyValueStoreContract(store)
        #expect(!store.isSyncing)
    }

    @Test func syncedKeepsTheContract() {
        runKeyValueStoreContract(synced(cloud: InMemoryKeyValueStore(), local: InMemoryKeyValueStore()))
        runKeyValueStoreContract(
            synced(cloud: InMemoryKeyValueStore(), local: InMemoryKeyValueStore(), availability: Availability(false)))
    }

    @Test func syncedWritesBothWhileTheCloudIsAvailable() {
        let cloud = InMemoryKeyValueStore()
        let local = InMemoryKeyValueStore()
        let store = synced(cloud: cloud, local: local)
        store.set(Data("v".utf8), forKey: "k")
        #expect(cloud.data(forKey: "k") == Data("v".utf8))
        #expect(local.data(forKey: "k") == Data("v".utf8))
        #expect(store.isSyncing)
    }

    @Test func syncedFallsBackToTheDeviceWithoutTheCloud() {
        let cloud = InMemoryKeyValueStore()
        let local = InMemoryKeyValueStore()
        let availability = Availability(false)
        let store = synced(cloud: cloud, local: local, availability: availability)

        store.set(Data("offline".utf8), forKey: "k")
        store.synchronize()
        #expect(!store.isSyncing)
        #expect(cloud.data(forKey: "k") == nil)
        #expect(cloud.synchronizeCount == 0)
        #expect(store.data(forKey: "k") == Data("offline".utf8))
    }

    @Test func syncedPushesTheValuesOfTheDeviceWhenTheCloudComesBack() {
        let cloud = InMemoryKeyValueStore()
        let local = InMemoryKeyValueStore()
        let availability = Availability(false)
        let store = synced(cloud: cloud, local: local, availability: availability)
        store.synchronize()
        store.set(Data("offline".utf8), forKey: "k")
        store.set(Data("mine".utf8), forKey: "other")
        cloud.set(Data("theirs".utf8), forKey: "other")

        availability.isAvailable = true
        store.synchronize()
        #expect(cloud.data(forKey: "k") == nil)

        cloud.receive(["other": Data("theirs".utf8)], change: .initialSync(["other"]))
        #expect(cloud.data(forKey: "k") == Data("offline".utf8))
        #expect(cloud.data(forKey: "other") == Data("theirs".utf8))
        #expect(store.data(forKey: "other") == Data("theirs".utf8))
        #expect(local.data(forKey: "other") == Data("theirs".utf8))

        store.set(Data("later".utf8), forKey: "other")
        cloud.remove(forKey: "k")
        cloud.receive([:], change: .initialSync([]))
        #expect(cloud.data(forKey: "k") == nil)
    }

    @Test func syncedPushesTheValuesOfTheDeviceWhenAnAccountArrives() {
        let cloud = InMemoryKeyValueStore()
        let local = InMemoryKeyValueStore()
        let availability = Availability(false)
        let store = synced(cloud: cloud, local: local, availability: availability)
        store.synchronize()
        store.set(Data("offline".utf8), forKey: "k")

        availability.isAvailable = true
        cloud.switchAccount(to: ["other": Data("theirs".utf8)])
        #expect(cloud.data(forKey: "k") == nil)
        #expect(store.data(forKey: "k") == Data("offline".utf8))

        cloud.receive([:], change: .initialSync(["other"]))
        #expect(cloud.data(forKey: "k") == Data("offline".utf8))
        #expect(local.data(forKey: "other") == Data("theirs".utf8))
    }

    @Test func syncedWaitsWhenNoOtherDeviceWroteAnything() {
        let cloud = InMemoryKeyValueStore()
        let local = InMemoryKeyValueStore()
        let availability = Availability(false)
        let store = synced(cloud: cloud, local: local, availability: availability)
        store.synchronize()
        store.set(Data("offline".utf8), forKey: "k")
        #expect(!store.isWaitingForFirstSync)

        availability.isAvailable = true
        store.synchronize()
        store.synchronize()
        #expect(store.isWaitingForFirstSync)
        #expect(cloud.data(forKey: "k") == nil)
    }

    @Test func syncedSendsItsValuesUpWhenStillWaitingAtALaterLaunch() {
        let cloud = InMemoryKeyValueStore()
        let local = InMemoryKeyValueStore()
        let availability = Availability(false)
        let clock = Clock()
        let first = synced(cloud: cloud, local: local, availability: availability, clock: clock)
        first.synchronize()
        first.set(Data("offline".utf8), forKey: "k")
        first.set(Data("mine".utf8), forKey: "other")
        availability.isAvailable = true
        first.synchronize()
        cloud.set(Data("theirs".utf8), forKey: "other")

        clock.advance(by: SyncedKeyValueStore.minimumWait - 1)
        let soon = synced(cloud: cloud, local: local, availability: availability, clock: clock)
        soon.synchronize()
        #expect(soon.isWaitingForFirstSync)
        #expect(cloud.data(forKey: "k") == nil)

        clock.advance(by: 1)
        let next = synced(cloud: cloud, local: local, availability: availability, clock: clock)
        #expect(next.isWaitingForFirstSync)
        next.synchronize()
        #expect(!next.isWaitingForFirstSync)
        #expect(cloud.data(forKey: "k") == Data("offline".utf8))
        #expect(cloud.data(forKey: "other") == Data("theirs".utf8))
        #expect(local.data(forKey: SyncedKeyValueStore.waitingKey) == nil)
    }

    @Test func syncedTreatsAnUnreadableWaitAsExpired() {
        let cloud = InMemoryKeyValueStore()
        let local = InMemoryKeyValueStore()
        local.set(Data("offline".utf8), forKey: "k")
        local.set(Data("not a date".utf8), forKey: SyncedKeyValueStore.waitingKey)

        let store = synced(cloud: cloud, local: local)
        store.synchronize()
        #expect(!store.isWaitingForFirstSync)
        #expect(cloud.data(forKey: "k") == Data("offline".utf8))
        #expect(local.data(forKey: SyncedKeyValueStore.waitingKey) == nil)
    }

    @Test func syncedDropsThePreviousAccountWhileWaiting() {
        let cloud = InMemoryKeyValueStore()
        let local = InMemoryKeyValueStore()
        local.set(Data("first".utf8), forKey: "k")
        let store = synced(cloud: cloud, local: local)
        store.synchronize()
        #expect(store.isWaitingForFirstSync)

        cloud.switchAccount(to: ["other": Data("second".utf8)])
        #expect(store.data(forKey: "k") == nil)
        #expect(local.data(forKey: "k") == nil)
        #expect(local.data(forKey: "other") == Data("second".utf8))
        #expect(!store.isWaitingForFirstSync)
        cloud.receive([:], change: .initialSync([]))
        #expect(cloud.data(forKey: "k") == nil)
    }

    @Test func syncedKeepsTheValuesOfTheDeviceWhenSigningOut() {
        let cloud = InMemoryKeyValueStore()
        let local = InMemoryKeyValueStore()
        let availability = Availability(true)
        let store = synced(cloud: cloud, local: local, availability: availability)
        cloud.receive([:], change: .initialSync([]))
        store.set(Data("mine".utf8), forKey: "k")

        availability.isAvailable = false
        cloud.switchAccount(to: [:])
        #expect(store.data(forKey: "k") == Data("mine".utf8))
        #expect(local.data(forKey: "k") == Data("mine".utf8))
    }

    @Test func syncedDropsTheValuesOfThePreviousAccount() {
        let cloud = InMemoryKeyValueStore()
        let local = InMemoryKeyValueStore()
        let store = synced(cloud: cloud, local: local)
        cloud.receive([:], change: .initialSync([]))
        store.set(Data("first".utf8), forKey: "k")
        store.set(Data("first".utf8), forKey: "other")

        cloud.switchAccount(to: ["other": Data("second".utf8)])
        #expect(store.data(forKey: "k") == nil)
        #expect(local.data(forKey: "k") == nil)
        #expect(store.data(forKey: "other") == Data("second".utf8))
    }

    @Test func syncedKeepsTheChangesOfOtherDevicesOnTheDevice() {
        let cloud = InMemoryKeyValueStore()
        let local = InMemoryKeyValueStore()
        let store = synced(cloud: cloud, local: local)
        let received = Received()
        let observation = store.onExternalChange { received.append($0) }

        cloud.receive(["k": Data("remote".utf8)])
        cloud.receive([:], change: .quotaViolation)
        observation.cancel()
        cloud.receive(["k": Data("unseen".utf8)])

        #expect(local.data(forKey: "k") == Data("unseen".utf8))
        #expect(received.all == [.keys(["k"]), .quotaViolation])
    }

    @Test func syncedIsReleasedWhileTheCloudLives() {
        let cloud = InMemoryKeyValueStore()
        var store: SyncedKeyValueStore? = synced(cloud: cloud, local: InMemoryKeyValueStore())
        weak let released = store
        store = nil
        #expect(store == nil)
        #expect(released == nil)
        cloud.receive(["k": Data("v".utf8)])
    }

    @Test func readsTheReasonOfAnExternalChange() {
        #expect(
            UbiquitousKeyValueStore.change(from: [
                NSUbiquitousKeyValueStoreChangeReasonKey: NSUbiquitousKeyValueStoreServerChange,
                NSUbiquitousKeyValueStoreChangedKeysKey: ["a", "b"],
            ]) == .keys(["a", "b"]))
        #expect(
            UbiquitousKeyValueStore.change(from: [
                NSUbiquitousKeyValueStoreChangeReasonKey: NSUbiquitousKeyValueStoreInitialSyncChange,
                NSUbiquitousKeyValueStoreChangedKeysKey: ["a"],
            ]) == .initialSync(["a"]))
        #expect(
            UbiquitousKeyValueStore.change(from: [
                NSUbiquitousKeyValueStoreChangeReasonKey: NSUbiquitousKeyValueStoreAccountChange
            ]) == .all)
        #expect(
            UbiquitousKeyValueStore.change(from: [
                NSUbiquitousKeyValueStoreChangeReasonKey: NSUbiquitousKeyValueStoreQuotaViolationChange
            ]) == .quotaViolation)
    }

    @Test func cancelsAnObservationOnce() {
        let received = Received()
        let observation = KeyValueObservation { received.append(.all) }
        observation.cancel()
        observation.cancel()
        #expect(received.all == [.all])
    }
}
