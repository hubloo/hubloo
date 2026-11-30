import Foundation
import Testing

@testable import Kit

extension MachineConnectionTests {
    @Test func reloadsWhenTheServiceIsBehindTheCache() async {
        answerSessions(cursor: 3)
        let socket = stream.queue(cursor: 3)
        let machine = connection(lastSeq: 7)

        await machine.start()
        await live(machine)

        #expect(await recorder.reloads == [3])
        #expect(socket.subscriptions == [3])
        await machine.stop()
    }

    @Test func replaysFromTheReloadCursorWhenHelloIsAhead() async {
        answerSessions(cursor: 40)
        let socket = stream.queue(cursor: 50)
        let machine = connection(lastSeq: 0)
        await machine.start()
        await live(machine)

        socket.push(event(41))

        #expect(socket.subscriptions == [40])
        await eventually("the replay") { await machine.lastSeq == 41 }
    }

    @Test func replaysFromTheFirstEventAfterAnEmptyReload() async {
        answerSessions(cursor: 0)
        let socket = stream.queue(cursor: 0)
        let machine = connection(lastSeq: 0)
        await machine.start()
        await live(machine)

        socket.push(event(1))

        #expect(socket.subscriptions == [0])
        await eventually("the first event") { await recorder.events == [1] }
        #expect(!socket.closed)
        await machine.stop()
    }

    @Test func backsOffAGapThatComesBackBeforeAPong() async {
        let first = stream.queue()
        let second = stream.queue()
        let third = stream.queue()
        let fourth = stream.queue()
        let machine = connection(lastSeq: 7)
        await machine.start()
        await live(machine)

        first.push(event(9))
        await eventually("the immediate retry") { second.subscriptions == [7] }
        second.push(event(8))
        second.push(event(10))
        await eventually("the delay") { sleeper.pending.contains(.seconds(1)) }
        #expect(third.subscriptions.isEmpty)
        await sleeper.fire(.seconds(1))
        await eventually("the third subscription") { third.subscriptions == [8] }

        await sleeper.fire(.seconds(15))
        await pong(1, on: third)
        third.push(event(10))
        await eventually("the immediate retry after a pong") { fourth.subscriptions == [8] }
        await machine.stop()
    }
}
