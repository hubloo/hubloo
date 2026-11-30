import Foundation
import Testing

@testable import Kit

extension MachineConnectionTests {
    @Test func handsNothingOverOnceStopped() async {
        let socket = stream.queue()
        let machine = connection()
        await machine.start()
        await live(machine)

        await machine.stop()
        let count = await recorder.updates.count
        socket.push(event(8))
        await machine.reconnectNow()

        #expect(await recorder.updates.count == count)
        #expect(await recorder.events.isEmpty)
    }

    @Test func restartsWithOneRunOnly() async {
        stream.queueFailure()
        let machine = connection()
        await machine.start()
        await eventually("the delay") { sleeper.pending.contains(.milliseconds(500)) }
        await machine.stop()
        let socket = stream.queue()

        await machine.start()

        await live(machine)
        #expect(socket.subscriptions == [7])
        #expect(stream.attempts == 2)
        #expect(sleeper.pending.allSatisfy { $0 != .milliseconds(500) })
        #expect(await recorder.states.suffix(2) == [.connecting, .live])
        await machine.stop()
    }
}
