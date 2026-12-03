import Foundation
import Testing

@testable import Kit

/// What the state of a connection tells of its retries: when the next one is due, and how many
/// failures came in a row.
extension MachineConnectionTests {
    @Test func tellsWhenTheNextTryIsDueThenThatOneIsUnderway() async {
        stream.queueFailure()
        let silent = stream.queue(hello: false)
        let machine = connection()
        await machine.start()

        await eventually("the delay") { sleeper.pending.contains(.milliseconds(500)) }
        #expect(await machine.state == .reconnecting(attempt: 1, next: Self.now + 0.5))

        await sleeper.fire(.milliseconds(500))

        await eventually("the handshake") { sleeper.pending.contains(.seconds(10)) }
        #expect(await machine.state == .reconnecting(attempt: 1, next: nil))
        #expect(!silent.closed)
        await machine.stop()
    }

    @Test func aRetryAskedForKeepsCountingTheFailuresInARow() async {
        stream.queueFailure()
        stream.queueFailure()
        stream.queueFailure()
        let socket = stream.queue()
        let machine = connection()
        await machine.start()
        await sleeper.fire(.milliseconds(500))
        await eventually("the second delay") { sleeper.pending.contains(.seconds(1)) }

        await machine.reconnectNow()

        await eventually("the third failure") {
            await machine.state == .reconnecting(attempt: 3, next: Self.now + 0.5)
        }
        await sleeper.fire(.milliseconds(500))
        await live(machine)
        #expect(socket.subscriptions == [7])
        let delays = sleeper.requested.filter { $0 < SyncPolicy().handshakeTimeout }
        #expect(delays == [.milliseconds(500), .seconds(1), .milliseconds(500)], "the delays start over")
        #expect(
            await recorder.states == [
                .connecting,
                .reconnecting(attempt: 1, next: Self.now + 0.5), .reconnecting(attempt: 1, next: nil),
                .reconnecting(attempt: 2, next: Self.now + 1), .reconnecting(attempt: 2, next: nil),
                .reconnecting(attempt: 3, next: Self.now + 0.5), .reconnecting(attempt: 3, next: nil),
                .live,
            ])
        await machine.stop()
    }

    @Test func aPongEndsTheFailuresInARow() async {
        stream.queueFailure()
        let first = stream.queue()
        let second = stream.queue()
        let machine = connection()
        await machine.start()
        await sleeper.fire(.milliseconds(500))
        await live(machine)

        first.close()

        await eventually("a stream that broke before a pong counts on") {
            await machine.state == .reconnecting(attempt: 2, next: Self.now + 1)
        }
        await sleeper.fire(.seconds(1))
        await live(machine)
        await pong(1, on: second)

        second.close()

        await eventually("a stream that broke after a pong counts from one") {
            await machine.state == .reconnecting(attempt: 1, next: Self.now + 0.5)
        }
        await machine.stop()
    }
}
