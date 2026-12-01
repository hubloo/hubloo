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
        var entries = ObservedEntries<String, Int>(["a": 1, "b": 2])
        let first = observed { _ = entries.observed("a") }
        entries["b"] = 3
        #expect(!first.value)
        entries["a"] = 4
        #expect(first.value)
    }

    @Test func anEntryChangedInPlaceTellsItsReader() {
        var entries = ObservedEntries<String, [Int]>(["a": [1]])
        let first = observed { _ = entries.observed("a") }
        entries["a", default: []].append(2)
        #expect(first.value)
        #expect(entries["a"] == [1, 2])
    }

    @Test func anEntryReadBeforeItExistsIsToldWhenItComes() {
        var entries = ObservedEntries<String, Int>()
        let first = observed { _ = entries.observed("a") }
        entries["a"] = 1
        #expect(first.value)
    }

    @Test func anEntryRemovedTellsItsReaderAndDropsItsBox() {
        var entries = ObservedEntries<String, Int>(["a": 1])
        let first = observed { _ = entries.observed("a") }
        #expect(entries.boxCount == 1)
        entries.removeValue(forKey: "a")
        #expect(first.value)
        #expect(entries.boxCount == 0)
    }

    @Test func theWholeIsToldOfAnyChange() {
        var entries = ObservedEntries<String, Int>(["a": 1])
        let all = observed { _ = entries.observedAll() }
        entries["b"] = 2
        #expect(all.value)
    }

    @Test func anUpdateTellsOnlyTheEntriesThatDiffer() {
        var entries = ObservedEntries<String, Int>(["a": 1, "b": 2, "c": 3])
        let first = observed { _ = entries.observed("a") }
        let second = observed { _ = entries.observed("b") }
        let third = observed { _ = entries.observed("c") }
        entries.update(to: ["a": 1, "b": 5])
        #expect(!first.value)
        #expect(second.value)
        #expect(third.value)
        #expect(entries.dictionary == ["a": 1, "b": 5])
    }

    @Test func aSetElementReadIsToldOfItsOwnChangesOnly() {
        var set = ObservedSet<String>()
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

        store.apply(delta("Hel"), from: "m1")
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
}

/// with returns value changed by change.
private func with<Value>(_ value: Value, _ change: (inout Value) -> Void) -> Value {
    var value = value
    change(&value)
    return value
}
