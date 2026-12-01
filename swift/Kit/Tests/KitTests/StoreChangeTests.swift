import Foundation
import Testing

@testable import Kit

/// Reads the next count changes of stream.
func next(_ count: Int, of stream: AsyncStream<SessionChange>) async -> [SessionChange] {
    var changes: [SessionChange] = []
    for await change in stream {
        changes.append(change)
        if changes.count == count { break }
    }
    return changes
}

@MainActor @Suite struct StoreChangeTests {
    let http = FakeHTTPTransport()
    let sleeper = ManualSleeper()

    @Test func tellsTheEventsAfterHelloFromThoseReplayed() async {
        let store = Store(sleep: sleeper.sleep)
        let stream = store.sessionChanges()
        store.apply(sessionEvent(1, session("ses_1")), from: "m1")
        store.apply(.hello(.with { $0.cursor = 3 }), from: "m1")
        store.apply(sessionEvent(3, session("ses_1", updated: 3)), from: "m1")
        store.apply(sessionEvent(4, session("ses_1", updated: 4)), from: "m1")

        let changes = await next(3, of: stream)

        #expect(changes.map(\.live) == [false, false, true])
        #expect(changes.map(\.previous?.updateTime.seconds) == [nil, 0, 3])
        #expect(changes.map(\.current?.updateTime.seconds) == [0, 3, 4])
        #expect(changes.allSatisfy { $0.machineID == "m1" && $0.sessionID == "ses_1" })
    }

    @Test func tellsAReloadAndAForgottenSessionAsCatchingUp() async {
        let store = Store(sleep: sleeper.sleep)
        let stream = store.sessionChanges()
        store.apply(.hello(.with { $0.cursor = 1 }), from: "m1")
        store.apply(sessionEvent(2, session("ses_1")), from: "m1")
        store.apply(.reload(sessions: [session("ses_2")], cursor: 5), from: "m1")

        let changes = await next(3, of: stream)

        #expect(changes.map(\.sessionID) == ["ses_1", "ses_1", "ses_2"])
        #expect(changes.map(\.live) == [true, false, false])
        #expect(changes[1].current == nil)
    }

    @Test func aReloadTellsOnlyTheSessionsThatChanged() async {
        let store = Store(sleep: sleeper.sleep)
        store.apply(.reload(sessions: [session("ses_1"), session("ses_2")], cursor: 5), from: "m1")
        let stream = store.sessionChanges()

        store.apply(.reload(sessions: [session("ses_1"), session("ses_2", updated: 6)], cursor: 6), from: "m1")
        store.apply(sessionEvent(7, session("ses_3")), from: "m1")

        let changes = await next(2, of: stream)

        #expect(changes.map(\.sessionID) == ["ses_2", "ses_3"])
        #expect(store.sessions().map(\.id).sorted() == ["ses_1", "ses_2", "ses_3"])
    }

    @Test func forgetsTheLiveCursorOfAMachineDisconnected() async {
        let store = Store(sleep: sleeper.sleep)
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        store.apply(.hello(.with { $0.cursor = 1 }), from: "m1")
        #expect(store.liveAfter["m1"] == 1)

        await store.disconnect(machine: "m1")

        #expect(store.liveAfter["m1"] == nil)
    }

    @Test func stopsTellingAStreamNoLongerRead() async {
        let store = Store(sleep: sleeper.sleep)
        let stream = store.sessionChanges()
        let reading = Task { await next(1, of: stream) }
        #expect(store.changeObservers.count == 1)
        reading.cancel()
        _ = await reading.value

        await eventually("the observer gone") { store.changeObservers.isEmpty }
    }
}
