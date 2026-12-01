import Foundation
import Testing

@testable import Kit

@Suite struct MachineConnectionFingerprintTests {
    let http = FakeHTTPTransport()
    let stream = FakeStreamTransport()
    let sleeper = ManualSleeper()
    let recorder = UpdateRecorder()
    let held = SessionsDigest.of([session("ses_1", updated: 10)])
    let other = SessionsDigest.of([session("ses_1", updated: 20)])

    func connection(lastSeq: Int64 = 7, held: Data?, policy: SyncPolicy = SyncPolicy()) -> MachineConnection {
        let recorder = recorder
        return MachineConnection(
            client: ServiceClient(transport: http), transport: stream, lastSeq: lastSeq, policy: policy,
            sleep: sleeper.sleep,
            random: { 1 }, fingerprint: { held }, onUpdate: { await recorder.record($0) })
    }

    /// Makes the service answer a ping, with a fingerprint when given, and waits until the
    /// connection has read the answer.
    func pong(_ nonce: Int64, on socket: FakeStreamConnection, cursor: Int64? = nil, sessions: Data = Data()) async {
        socket.push(
            .pong(
                .with {
                    $0.nonce = nonce
                    if let cursor {
                        $0.fingerprint = .with {
                            $0.cursor = cursor
                            $0.sessions = sessions
                            $0.activeSessions = sessions
                        }
                    }
                }))
        socket.push(.live(.with { $0.sessionID = "pong-\(nonce)" }))
        await eventually("the pong") {
            await recorder.updates.contains {
                if case .live(let live) = $0 { live.sessionID == "pong-\(nonce)" } else { false }
            }
        }
    }

    /// Makes the service answer the first ping with a fingerprint, without waiting.
    func socketPong(_ socket: FakeStreamConnection, cursor: Int64, sessions: Data) {
        socket.push(
            .pong(
                .with {
                    $0.nonce = 1
                    $0.fingerprint = .with {
                        $0.cursor = cursor
                        $0.sessions = sessions
                        $0.activeSessions = sessions
                    }
                }))
    }

    /// Starts machine and waits until it is live and has sent its first ping.
    func firstPing(_ machine: MachineConnection, on socket: FakeStreamConnection) async {
        await machine.start()
        await eventually("live") { await machine.state == .live }
        await sleeper.fire(.seconds(15))
        await eventually("a ping") { socket.pings == [1] }
    }

    @Test func asksForTheFingerprintOnTheFirstPingThenEveryFourth() async {
        let socket = stream.queue()
        let machine = connection(held: held)
        await firstPing(machine, on: socket)
        await pong(1, on: socket)

        for nonce: Int64 in 2...5 {
            await sleeper.fire(.seconds(15))
            await eventually("ping \(nonce)") { socket.pings.count == nonce }
            await pong(nonce, on: socket)
        }

        #expect(socket.fingerprintPings == [1, 5])
        await machine.stop()
    }

    @Test func neverAsksWithoutAFingerprintToCompare() async {
        let socket = stream.queue()
        let machine = MachineConnection(
            client: ServiceClient(transport: http), transport: stream, lastSeq: 7, sleep: sleeper.sleep,
            random: { 1 }, onUpdate: { _ in })
        await firstPing(machine, on: socket)

        #expect(socket.fingerprintPings.isEmpty)
        await machine.stop()
    }

    @Test func comparesNothingWithAServiceThatDoesNotDigestTheActiveSessionsApart() async {
        let first = stream.queue()
        let machine = connection(held: held)
        await firstPing(machine, on: first)

        // An older service digests every session, the archived ones the app no longer holds included.
        first.push(
            .pong(
                .with {
                    $0.nonce = 1
                    $0.fingerprint = .with {
                        $0.cursor = 7
                        $0.sessions = other
                    }
                }))
        first.push(.live(.with { $0.sessionID = "after" }))
        await eventually("the pong") {
            await recorder.updates.contains {
                if case .live(let live) = $0 { live.sessionID == "after" } else { false }
            }
        }

        #expect(!first.closed)
        #expect(await recorder.reloads.isEmpty)
        await machine.stop()
    }

    @Test func reloadsWhenTheSessionsHeldDifferAtTheSameCursor() async {
        var answer = Hubloo_V1_ListSessionsResponse()
        answer.sessions = [session("ses_1", updated: 20)]
        answer.cursor = 9
        http.on("GET", "/v1/sessions", answer: answer)
        let first = stream.queue()
        let second = stream.queue()
        let machine = connection(held: held)
        await firstPing(machine, on: first)

        socketPong(first, cursor: 7, sessions: other)

        await eventually("the second subscription") { second.subscriptions == [9] }
        #expect(first.closed)
        #expect(await recorder.reloads == [9])
        #expect(sleeper.requested.allSatisfy { $0 != .milliseconds(500) }, "the reload comes right away")
        await machine.stop()
    }

    @Test func backsOffAndComparesNothingAtTheCursorOfTheReloadItCaused() async {
        var answer = Hubloo_V1_ListSessionsResponse()
        answer.cursor = 9
        http.on("GET", "/v1/sessions", answer: answer)
        let first = stream.queue()
        let second = stream.queue()
        var policy = SyncPolicy()
        policy.fingerprintEvery = 1
        let machine = connection(held: held, policy: policy)
        await firstPing(machine, on: first)
        socketPong(first, cursor: 7, sessions: other)
        await eventually("the second subscription") { second.subscriptions == [9] }

        for nonce: Int64 in 2...3 {
            await sleeper.fire(.seconds(15))
            await eventually("ping \(nonce)") { second.pings.last == nonce }
            await pong(nonce, on: second, cursor: 9, sessions: other)
        }

        #expect(second.fingerprintPings == [3], "a fingerprint that differed doubles the pings between two")
        #expect(!second.closed)
        #expect(await recorder.reloads == [9])
        await machine.stop()
    }

    @Test func keepsTheStreamWhenTheSessionsHeldMatch() async {
        let socket = stream.queue()
        let machine = connection(held: held)
        await firstPing(machine, on: socket)

        await pong(1, on: socket, cursor: 7, sessions: held)

        #expect(!socket.closed)
        #expect(http.requests.isEmpty)
        await machine.stop()
    }

    @Test func comparesNothingAtAnotherCursor() async {
        let socket = stream.queue()
        let machine = connection(held: held)
        await firstPing(machine, on: socket)

        await pong(1, on: socket, cursor: 8, sessions: other)

        #expect(!socket.closed)
        #expect(http.requests.isEmpty)
        await machine.stop()
    }

    @Test func comparesNothingWhenTheOwnerHasNoDigest() async {
        let socket = stream.queue()
        let machine = connection(held: nil)
        await firstPing(machine, on: socket)

        await pong(1, on: socket, cursor: 7, sessions: other)

        #expect(socket.fingerprintPings == [1])
        #expect(!socket.closed)
        #expect(http.requests.isEmpty)
        await machine.stop()
    }
}
