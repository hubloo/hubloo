import Foundation
import Testing

@testable import Kit

extension StoreTests {
    /// The service computes the same digest: its tests hold this vector too.
    @Test func digestsTheSessionsSortedByID() {
        var later = session("ses_b")
        later.updateTime = .with {
            $0.seconds = 1_764_496_800
            $0.nanos = 123
        }
        var earlier = session("ses_a")
        earlier.updateTime = .with {
            $0.seconds = 1
            $0.nanos = 500_000_000
        }

        let digest = SessionsDigest.of([later, earlier])

        #expect(hex(digest) == "ba0035a745b21a3c4020dba962139c953714c30bb3820c6dd1b542d52b654936")
        #expect(SessionsDigest.of([earlier, later]) == digest)
        #expect(hex(SessionsDigest.of([])) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    @Test func digestsTheSessionsOfOneMachine() async {
        let store = makeStore()
        store.apply(
            .reload(sessions: [session("ses_1", updated: 1), session("ses_old", archived: true)], cursor: 3), from: "m1"
        )
        store.apply(sessionEvent(1, session("ses_2", updated: 2)), from: "m2")

        #expect(
            await store.sessionsDigest(of: "m1")
                == SessionsDigest.of([session("ses_1", updated: 1), session("ses_old", archived: true)]))
        #expect(await store.sessionsDigest(of: "m2") == SessionsDigest.of([session("ses_2", updated: 2)]))
    }

    @Test func reloadsAMachineWhoseFingerprintDiffers() async {
        let stream = FakeStreamTransport()
        let first = stream.queue(cursor: 5)
        let second = stream.queue(cursor: 5)
        var answer = Hubloo_V1_ListSessionsResponse()
        answer.sessions = [session("ses_1", updated: 1)]
        answer.cursor = 5
        http.on("GET", "/v1/sessions", answer: answer)
        let store = makeStore()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: stream)
        await eventually("live") { store.connectionState(of: "m1") == .live }
        answer.sessions = [session("ses_1", updated: 2)]
        http.on("GET", "/v1/sessions", answer: answer)
        await sleeper.fire(.seconds(15))
        await eventually("a ping") { first.fingerprintPings == [1] }

        first.push(
            .pong(
                .with {
                    $0.nonce = 1
                    $0.fingerprint = .with {
                        $0.cursor = 5
                        $0.sessions = SessionsDigest.of([session("ses_1", updated: 2)])
                    }
                }))

        await eventually("the second subscription") { second.subscriptions == [5] }
        await eventually("the reload") { store.session("ses_1")?.updateTime.seconds == 2 }
        await store.disconnect(machine: "m1")
    }
}

private func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}
