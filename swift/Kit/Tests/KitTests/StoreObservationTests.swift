import Foundation
import Observation
import Synchronization
import Testing

@testable import Kit

/// Fired records that an observation fired.
private final class Fired: Sendable {
    private let state = Mutex(false)

    var value: Bool { state.withLock { $0 } }

    func fire() {
        state.withLock { $0 = true }
    }
}

/// Observed records whether the observation of what read reads fires.
@MainActor
private func observed(_ read: () -> Void) -> Fired {
    let fired = Fired()
    withObservationTracking(read) { fired.fire() }
    return fired
}

@MainActor @Suite struct ObservedEntriesTests {
    @Test func anEntryReadIsToldOfItsOwnChangesOnly() {
        let entries = ObservedEntries<String, Int>(["a": 1, "b": 2])
        let first = observed { _ = entries.observed("a") }
        entries["b"] = 3
        #expect(!first.value)
        entries["a"] = 4
        #expect(first.value)
    }

    @Test func anEntryChangedInPlaceTellsItsReader() {
        let entries = ObservedEntries<String, [Int]>(["a": [1]])
        let first = observed { _ = entries.observed("a") }
        entries["a", default: []].append(2)
        #expect(first.value)
        #expect(entries["a"] == [1, 2])
    }

    @Test func anEntryReadBeforeItExistsIsToldWhenItComes() {
        let entries = ObservedEntries<String, Int>()
        let first = observed { _ = entries.observed("a") }
        entries["a"] = 1
        #expect(first.value)
    }

    @Test func anEntryRemovedTellsItsReaderAndDropsItsBox() {
        let entries = ObservedEntries<String, Int>(["a": 1])
        let first = observed { _ = entries.observed("a") }
        #expect(entries.boxCount == 1)
        entries.removeValue(forKey: "a")
        #expect(first.value)
        #expect(entries.boxCount == 0)
    }

    @Test func aReaderWatchingAgainAsAnEntryGoesIsToldWhenItComesBack() {
        let entries = ObservedEntries<String, Int>(["a": 1])
        let back = Fired()
        withObservationTracking {
            _ = entries.observed("a")
        } onChange: {
            MainActor.assumeIsolated {
                withObservationTracking {
                    _ = entries.observed("a")
                } onChange: {
                    back.fire()
                }
            }
        }

        entries["a"] = nil
        #expect(!back.value)
        entries["a"] = 2
        #expect(back.value)
    }

    @Test func theWholeIsToldOfAnyChange() {
        let entries = ObservedEntries<String, Int>(["a": 1])
        let all = observed { _ = entries.observedAll() }
        entries["b"] = 2
        #expect(all.value)
    }

    @Test func anUpdateTellsOnlyTheEntriesThatDiffer() {
        let entries = ObservedEntries<String, Int>(["a": 1, "b": 2, "c": 3])
        let first = observed { _ = entries.observed("a") }
        let second = observed { _ = entries.observed("b") }
        let third = observed { _ = entries.observed("c") }
        entries.update(to: ["a": 1, "b": 5])
        #expect(!first.value)
        #expect(second.value)
        #expect(third.value)
        #expect(entries.dictionary == ["a": 1, "b": 5])
    }

    @Test func aSetElementReadBeforeItComesKeepsItsBoxUntilItGoes() {
        let set = ObservedSet<String>()
        let first = observed { _ = set.observedContains("a") }
        set.remove("a")
        #expect(set.boxCount == 1, "its reader waits for it")
        set.insert("a")
        #expect(first.value)
        set.remove("a")
        #expect(set.boxCount == 0)
    }

    @Test func aSetElementReadIsToldOfItsOwnChangesOnly() {
        let set = ObservedSet<String>()
        let first = observed { _ = set.observedContains("a") }
        set.insert("b")
        #expect(!first.value)
        set.insert("a")
        #expect(first.value)
        #expect(set.contains("a"))
    }
}

/// A view of one session reads only that session: the events of another, of which a busy user has
/// twenty streaming, never redraw it.
@MainActor @Suite struct StoreObservationTests {
    func makeStore() -> Store {
        let store = Store(
            snapshot: StoreSnapshot(machines: ["m1": .init(sessions: [session("ses_1"), session("ses_2")])]))
        store.apply(.state(.live), from: "m1")
        return store
    }

    @Test func aSessionReadIsNotToldOfTheEventsOfAnother() {
        let store = makeStore()
        let first = observed {
            _ = store.session("ses_1")
            _ = store.machine(of: "ses_1")
            _ = store.items(for: "ses_1")
            _ = store.hasOlderItems(for: "ses_1")
            _ = store.pendingMessages(for: "ses_1")
            _ = store.liveState(for: "ses_1")
            _ = store.modules(for: "ses_1")
            _ = store.gitState(for: "ses_1")
            _ = store.isLive("ses_1")
        }

        store.apply(sessionEvent(1, session("ses_2", updated: 5)), from: "m1")
        store.apply(itemEvent(2, item("itm_1", at: 1, in: "ses_2")), from: "m1")
        store.apply(
            .event(
                .with {
                    $0.seq = 3
                    $0.git = .with {
                        $0.sessionID = "ses_2"
                        $0.branch = "main"
                    }
                }), from: "m1")
        store.apply(
            .event(
                .with {
                    $0.seq = 4
                    $0.module = .with {
                        $0.sessionID = "ses_2"
                        $0.moduleID = "context"
                        $0.version = 1
                    }
                }), from: "m1")
        store.apply(
            .live(
                .with {
                    $0.sessionID = "ses_2"
                    $0.textDelta = .with {
                        $0.itemID = "itm_2"
                        $0.text = "Hi"
                    }
                }), from: "m1")
        store.flushLive()

        #expect(!first.value)
    }

    @Test func theActivityIsNotToldOfTheTextStreamed() {
        let store = makeStore()
        let activity = observed { _ = store.activity(for: "ses_1") }

        store.apply(delta("Hel", at: 0), from: "m1")
        store.flushLive()
        #expect(!activity.value)

        store.apply(
            .live(
                .with {
                    $0.sessionID = "ses_1"
                    $0.activity = .with { $0.phase = .thinking }
                }), from: "m1")
        store.flushLive()
        #expect(activity.value)
    }

    @Test func aReaderToldOfAChangeMayReadTheStoreAtOnce() {
        let store = makeStore()
        let read = Fired()
        // The handler runs before the change, on the main actor that writes: it reads the entry
        // changing, the whole and another entry, as a view model following the store does.
        withObservationTracking {
            _ = store.session("ses_1")
            _ = store.items(for: "ses_1")
            _ = store.isLive("ses_1")
        } onChange: {
            MainActor.assumeIsolated {
                _ = store.session("ses_1")
                _ = store.sessions(includeArchived: true)
                _ = store.items(for: "ses_1")
                _ = store.isLive("ses_2")
                _ = store.latestSessionID(on: nil)
                read.fire()
            }
        }

        store.apply(sessionEvent(1, session("ses_1", updated: 5)), from: "m1")

        #expect(read.value)
        #expect(store.session("ses_1")?.updateTime.seconds == 5)
    }

    @Test func aReaderOfAListToldOfAnItemMayReadTheListAtOnce() async {
        let store = makeStore()
        store.itemLists[ItemList(sessionID: "ses_1", scope: .all)] = []
        let counted = Fired()
        withObservationTracking {
            _ = store.items(for: "ses_1")
        } onChange: {
            MainActor.assumeIsolated {
                _ = store.items(for: "ses_1")?.count
                counted.fire()
            }
        }

        store.apply(itemEvent(1, item("itm_1", at: 1)), from: "m1")

        #expect(counted.value)
        #expect(store.items(for: "ses_1")?.map(\.id) == ["itm_1"])
    }

    @Test func aSessionReadIsToldOfItsOwnEvents() {
        let store = makeStore()
        let first = observed { _ = store.session("ses_1") }
        store.apply(sessionEvent(1, session("ses_1", updated: 5)), from: "m1")
        #expect(first.value)
    }

    @Test func aSessionForgottenTellsItsReaderAndComesBackObserved() async {
        let store = makeStore()
        let gone = observed { _ = store.session("ses_1") }
        store.apply(sessionEvent(1, with(session("ses_1")) { $0.deleted = true }), from: "m1")
        #expect(gone.value)
        #expect(store.session("ses_1") == nil)

        let back = observed { _ = store.session("ses_1") }
        store.apply(sessionEvent(2, session("ses_1", updated: 9)), from: "m1")
        #expect(back.value)
    }

    @Test func theWindowIsNotToldOfAnotherSessionComing() {
        let store = makeStore()
        let window = observed {
            _ = store.session("ses_1")
            _ = store.machine(of: "ses_1")
            _ = store.connectionState(of: "m1")
            _ = store.latestSessionID(on: "m1")
        }
        store.apply(sessionEvent(1, session("ses_3", updated: -1)), from: "m1")
        #expect(!window.value)
    }

    @Test func theConnectionOfAMachineIsReadApartFromTheOthers() {
        let store = makeStore()
        let chat = observed { _ = store.connectionState(of: "m1") }
        let all = observed { _ = store.connectionStates }
        store.apply(.state(.connecting), from: "m2")
        #expect(!chat.value, "a chat of m1 is not told of m2")
        #expect(all.value, "a reader of every machine is")

        let again = observed { _ = store.connectionState(of: "m1") }
        store.apply(.state(.reconnecting(attempt: 2, next: nil)), from: "m1")
        #expect(again.value)
        #expect(store.connectionState(of: "m1") == .reconnecting(attempt: 2, next: nil))

        let unknown = observed { _ = store.connectionState(of: "m3") }
        store.apply(.state(.live), from: "m3")
        #expect(unknown.value, "a machine read before it is known tells its reader as it comes")
    }
}

/// with returns value changed by change.
private func with<Value>(_ value: Value, _ change: (inout Value) -> Void) -> Value {
    var value = value
    change(&value)
    return value
}
