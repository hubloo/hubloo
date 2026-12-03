import Foundation
import Testing

@testable import Kit

@Suite struct MachineConnectionTests {
    let http = FakeHTTPTransport()
    let stream = FakeStreamTransport()
    let sleeper = ManualSleeper()
    let recorder = UpdateRecorder()
    /// The time of the clock of the connections: the next try is due a delay after it.
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func connection(lastSeq: Int64 = 7, identity: String = "") -> MachineConnection {
        let recorder = recorder
        return MachineConnection(
            client: ServiceClient(transport: http), transport: stream, lastSeq: lastSeq, identity: identity,
            sleep: sleeper.sleep, now: { Self.now },
            random: { 1 }, onUpdate: { await recorder.record($0) })
    }

    func answerSessions(cursor: Int64) {
        var answer = Hubloo_V1_ListSessionsResponse()
        answer.sessions = [.with { $0.id = "ses_1" }]
        answer.cursor = cursor
        http.on("GET", "/v1/sessions", answer: answer)
    }

    /// Makes the service answer a ping, and waits until the connection has read the answer.
    func pong(_ nonce: Int64, on socket: FakeStreamConnection) async {
        socket.push(.pong(.with { $0.nonce = nonce }))
        socket.push(.live(.with { $0.sessionID = "pong-\(nonce)" }))
        await eventually("the pong") {
            await recorder.updates.contains {
                if case .live(let live) = $0 { live.sessionID == "pong-\(nonce)" } else { false }
            }
        }
    }

    func live(_ machine: MachineConnection) async {
        await eventually("live") { await machine.state == .live }
    }

    @Test func subscribesAfterTheCursorOfTheCacheOnceHelloArrives() async {
        let socket = stream.queue()
        let machine = connection(lastSeq: 7)

        await machine.start()
        await live(machine)

        #expect(socket.subscriptions == [7])
        #expect(http.requests.isEmpty)
        #expect(await recorder.states == [.connecting, .live])
        #expect(await recorder.updates.contains { if case .hello = $0 { true } else { false } })
        await machine.stop()
    }

    @Test func reloadsTheSessionsWithoutCursor() async {
        answerSessions(cursor: 12)
        let socket = stream.queue()
        let machine = connection(lastSeq: 0)

        await machine.start()
        await live(machine)

        #expect(await recorder.reloads == [12])
        #expect(socket.subscriptions == [12])
        #expect(await machine.lastSeq == 12)
        await machine.stop()
    }

    @Test func appliesTheReplayInOrderAndSkipsWhatItHas() async {
        let socket = stream.queue()
        let machine = connection(lastSeq: 7)
        await machine.start()
        await live(machine)

        for seq: Int64 in [6, 7, 8, 9, 9, 10] { socket.push(event(seq)) }

        await eventually("the replay") { await machine.lastSeq == 10 }
        #expect(await recorder.events == [8, 9, 10])
        #expect(!socket.closed)
        await machine.stop()
    }

    @Test func forwardsTheLiveEvents() async {
        let socket = stream.queue()
        let machine = connection()
        await machine.start()
        await live(machine)

        socket.push(.live(.with { $0.sessionID = "ses_1" }))

        await eventually("the live event") {
            await recorder.updates.contains {
                if case .live(let live) = $0 { live.sessionID == "ses_1" } else { false }
            }
        }
        await machine.stop()
    }

    @Test func dropsAGapAndResubscribesAfterTheLastEventApplied() async {
        let first = stream.queue()
        let second = stream.queue()
        let machine = connection(lastSeq: 7)
        await machine.start()
        await live(machine)

        first.push(event(8))
        first.push(event(10))

        await eventually("the second subscription") { second.subscriptions == [8] }
        #expect(first.closed)
        #expect(await recorder.events == [8])
        #expect(sleeper.requested.allSatisfy { $0 != .milliseconds(500) })
        second.push(event(9))
        second.push(event(10))
        await eventually("the replay") { await machine.lastSeq == 10 }
        await machine.stop()
    }

    @Test func reloadsOnResyncThenResubscribesFromTheNewCursor() async {
        answerSessions(cursor: 40)
        let first = stream.queue()
        let second = stream.queue()
        let machine = connection(lastSeq: 7)
        await machine.start()
        await live(machine)

        first.push(.resync(.with { $0.reason = "too old" }))

        await eventually("the second subscription") { second.subscriptions == [40] }
        #expect(first.closed)
        #expect(await recorder.reloads == [40])
        #expect(http.requests.map(\.path) == ["/v1/sessions?page_size=500"])
        await machine.stop()
    }

    @Test func resumesAfterTheCursorOfTheSameService() async {
        let socket = stream.queue(identity: "mch_1")
        let machine = connection(lastSeq: 7, identity: "mch_1")

        await machine.start()
        await live(machine)

        #expect(socket.subscriptions == [7])
        #expect(http.requests.isEmpty)
        await machine.stop()
    }

    @Test func reloadsWhenAnotherServiceAnswers() async {
        answerSessions(cursor: 3)
        let socket = stream.queue(identity: "mch_2")
        let machine = connection(lastSeq: 7, identity: "mch_1")

        await machine.start()
        await live(machine)

        #expect(await recorder.reloads == [3])
        #expect(socket.subscriptions == [3])
        #expect(await machine.identity == "mch_2")
        await machine.stop()
    }

    @Test func learnsTheIdentityOfTheServiceFromHello() async {
        answerSessions(cursor: 2)
        let first = stream.queue(identity: "mch_1")
        let second = stream.queue(identity: "mch_2")
        let machine = connection(lastSeq: 7)
        await machine.start()
        await live(machine)
        #expect(first.subscriptions == [7])

        first.close()
        await sleeper.fire(.milliseconds(500))

        await eventually("the second subscription") { second.subscriptions == [2] }
        #expect(await recorder.reloads == [2])
        await machine.stop()
    }

    @Test func retriesWithAGrowingDelay() async {
        stream.queueFailure()
        stream.queueFailure()
        stream.queueFailure()
        let socket = stream.queue()
        let machine = connection()

        await machine.start()
        await sleeper.fire(.milliseconds(500))
        await sleeper.fire(.seconds(1))
        await sleeper.fire(.seconds(2))
        await live(machine)

        #expect(socket.subscriptions == [7])
        #expect(stream.attempts == 4)
        #expect(
            await recorder.states == [
                .connecting,
                .reconnecting(attempt: 1, next: Self.now + 0.5), .reconnecting(attempt: 1, next: nil),
                .reconnecting(attempt: 2, next: Self.now + 1), .reconnecting(attempt: 2, next: nil),
                .reconnecting(attempt: 3, next: Self.now + 2), .reconnecting(attempt: 3, next: nil),
                .live,
            ])
        await machine.stop()
    }

    @Test func backsOffExponentiallyWithJitterUpToTheCap() {
        let policy = SyncPolicy()
        #expect(policy.backoff(attempt: 1, random: 1) == .milliseconds(500))
        #expect(policy.backoff(attempt: 1, random: 0) == .milliseconds(250))
        #expect(policy.backoff(attempt: 4, random: 1) == .seconds(4))
        #expect(policy.backoff(attempt: 7, random: 1) == .seconds(30))
        #expect(policy.backoff(attempt: 1000, random: 0) == .seconds(15))
    }

    @Test func reconnectNowSkipsThePendingDelay() async {
        stream.queueFailure()
        let socket = stream.queue()
        let machine = connection()
        await machine.start()
        await eventually("the delay") { sleeper.pending.contains(.milliseconds(500)) }

        await machine.reconnectNow()

        await live(machine)
        #expect(socket.subscriptions == [7])
        await machine.stop()
    }

    @Test func pingsAndDropsTheConnectionAfterTwoMissedPongs() async {
        let first = stream.queue()
        let second = stream.queue()
        let machine = connection()
        await machine.start()
        await live(machine)

        await sleeper.fire(.seconds(15))
        await eventually("a ping") { first.pings == [1] }
        await pong(1, on: first)
        await sleeper.fire(.seconds(15))
        await eventually("a second ping") { first.pings == [1, 2] }
        await sleeper.fire(.seconds(15))
        await eventually("a third ping") { first.pings == [1, 2, 3] }
        #expect(!first.closed)
        await sleeper.fire(.seconds(15))

        await eventually("the drop") { first.closed }
        await sleeper.fire(.milliseconds(500))
        await eventually("the second subscription") { second.subscriptions == [7] }
        await machine.stop()
    }

    @Test func reconnectNowProbesALiveConnection() async {
        let first = stream.queue()
        let second = stream.queue()
        let machine = connection()
        await machine.start()
        await live(machine)

        await machine.reconnectNow()

        #expect(first.pings == [1])
        await sleeper.fire(.seconds(5))
        await eventually("the drop") { first.closed }
        await sleeper.fire(.milliseconds(500))
        await eventually("the second subscription") { second.subscriptions == [7] }
        await machine.stop()
    }

    @Test func aProbeAnsweredKeepsTheConnection() async {
        let socket = stream.queue()
        let machine = connection()
        await machine.start()
        await live(machine)

        await machine.reconnectNow()
        await pong(1, on: socket)
        await sleeper.fire(.seconds(5))

        await eventually("the next ping") { socket.pings == [1, 2] }
        #expect(!socket.closed)
        await machine.stop()
    }

    @Test func givesUpOnAServiceThatNeverSaysHello() async {
        let silent = stream.queue(hello: false)
        let machine = connection()
        await machine.start()

        await sleeper.fire(.seconds(10))

        await eventually("the drop") { silent.closed }
        await eventually("the retry") { await machine.state == .reconnecting(attempt: 1, next: Self.now + 0.5) }
        await machine.stop()
    }

    @Test func stopsOffline() async {
        let socket = stream.queue()
        let machine = connection()
        await machine.start()
        await live(machine)

        await machine.stop()

        #expect(socket.closed)
        #expect(await machine.state == .offline)
        #expect(await recorder.states.last == .offline)
        #expect(stream.attempts == 1)
    }

}
