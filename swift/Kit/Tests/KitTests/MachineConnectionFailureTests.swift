import Foundation
import Testing

@testable import Kit

extension MachineConnectionTests {
    @Test func tellsWhyTheStreamFailedToOpen() async {
        stream.queueFailure(RemoteMachineError.keyRefused)
        stream.queueFailure()
        let socket = stream.queue()
        let machine = connection()

        await machine.start()
        await sleeper.fire(.milliseconds(500))
        await sleeper.fire(.seconds(1))
        await live(machine)

        #expect(socket.subscriptions == [7])
        #expect(await recorder.failures == [.keyRefused, .unreachable])
        await machine.stop()
    }

    @Test func readsTheFailureOfAnError() {
        #expect(ConnectionFailure(RemoteMachineError.keyRefused) == .keyRefused)
        #expect(ConnectionFailure(RemoteMachineError.noPersonKey) == .keyRefused)
        #expect(ConnectionFailure(RemoteMachineError.keyNotKept) == .keyRefused)
        #expect(ConnectionFailure(RemoteMachineError.serverKeyMismatch) == .untrusted)
        #expect(ConnectionFailure(RemoteMachineError.serverProofMismatch) == .untrusted)
        #expect(ConnectionFailure(WebSocketError.upgradeRefused(status: 503)) == .unreachable)
        #expect(ConnectionFailure(TimeoutError()) == .unreachable)
    }
}
