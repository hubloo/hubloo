import Foundation
import Synchronization
import Testing

@testable import Kit

/// The connections hand their updates to an inbox the main actor drains about once per frame, in
/// one pass, in the order they came.
@MainActor @Suite struct StoreBatchingTests {
    let http = FakeHTTPTransport()
    let sleeper = ManualSleeper()

    func connectedStore(flushInterval: Duration = .milliseconds(16)) async -> (Store, FakeStreamConnection) {
        let stream = FakeStreamTransport()
        let connection = stream.queue()
        let store = Store(
            snapshot: StoreSnapshot(machines: ["m1": .init(sessions: [session("ses_1")], cursor: 1)]),
            flushInterval: flushInterval, sleep: sleeper.sleep)
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: stream)
        // The updates of the opening may come in two batches, the second waiting for the frame after
        // the first: drained here, the store goes live whatever its interval.
        await eventually("live") {
            store.drainInbox()
            return store.connectionState(of: "m1") == .live
        }
        return (store, connection)
    }

    @Test func appliesTheEventsOfABurstInOrderInOneBatch() async {
        let (store, connection) = await connectedStore()
        let changes = store.sessionChanges()
        for seq in Int64(2)...6 {
            connection.push(
                .event(
                    .with {
                        $0.seq = seq
                        $0.session = session("ses_1", updated: seq)
                    }))
        }
        await eventually("the burst") { store.session("ses_1")?.updateTime.seconds == 6 }

        var seen: [Int64] = []
        for await change in changes {
            seen.append(change.current?.updateTime.seconds ?? 0)
            if seen.count == 5 { break }
        }
        #expect(seen == [2, 3, 4, 5, 6])
        await store.disconnect(machine: "m1")
    }

    @Test func showsTheLiveTextOfABatchWithIt() async {
        let (store, connection) = await connectedStore()
        connection.push(
            .live(
                .with {
                    $0.sessionID = "ses_1"
                    $0.textDelta = .with {
                        $0.itemID = "itm_1"
                        $0.text = "Hello"
                    }
                }))
        // The batch shows the text it brought, without the wait of the flush of the live text.
        await eventually("the text") { store.liveState(for: "ses_1").text["itm_1"] == "Hello" }
        await store.disconnect(machine: "m1")
    }

    @Test func dropsTheUpdatesOfAConnectionReplaced() async {
        let (store, _) = await connectedStore()
        let token = store.machines["m1"]?.token ?? 0
        let stale = store.handler(for: "m1", token: token - 1)
        await stale(sessionEvent(2, session("ses_1", updated: 99)))
        store.drainInbox()
        #expect(store.session("ses_1")?.updateTime.seconds == 0)
        await store.disconnect(machine: "m1")
    }

    @Test func holdsABurstUntilTheNextFrame() async {
        let store = Store(flushInterval: .seconds(30), sleep: sleeper.sleep)
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        let token = store.machines["m1"]?.token ?? 0
        let handler = store.handler(for: "m1", token: token)
        store.lastDrain = .now
        await handler(sessionEvent(1, session("ses_1")))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(store.session("ses_1") == nil)
        #expect(!store.inbox.isEmpty)
        store.drainInbox()
        #expect(store.session("ses_1") != nil)
        await store.disconnect(machine: "m1")
    }

    @Test func appliesALoneEventAtOnce() async {
        let (store, connection) = await connectedStore(flushInterval: .seconds(3_600))
        store.drainInbox()
        store.lastDrain = nil
        // Within the thirty seconds of eventually, far from the hour of the interval: the event is
        // applied without waiting for a frame.
        connection.push(
            .event(
                .with {
                    $0.seq = 2
                    $0.session = session("ses_2")
                }))
        await eventually("the event") { store.session("ses_2") != nil }
        await store.disconnect(machine: "m1")
    }

    @Test func theFingerprintCountsTheBatchWaiting() async {
        let store = Store(flushInterval: .seconds(30), sleep: sleeper.sleep)
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        let token = store.machines["m1"]?.token ?? 0
        store.lastDrain = .now
        await store.handler(for: "m1", token: token)(sessionEvent(1, session("ses_1")))
        #expect(await store.sessionsDigest(of: "m1") == SessionsDigest.of([session("ses_1")]))
        await store.disconnect(machine: "m1")
    }
}

/// with returns value changed by change.
private func with<Value>(_ value: Value, _ change: (inout Value) -> Void) -> Value {
    var value = value
    change(&value)
    return value
}
