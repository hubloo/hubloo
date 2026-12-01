import Foundation
import Testing

@testable import Kit

/// The types that wait on SystemClock by default, run on it from the main actor as the app runs
/// them.
@MainActor @Suite struct SystemClockTests {
    @Test func sleepsForTheDurationAndHeedsTheCancellation() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        try await SystemClock.sleep(.milliseconds(20))
        #expect(clock.now - start >= .milliseconds(20))

        let waiting = Task { try await SystemClock.sleep(.seconds(60)) }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }

    @Test func theDeviceFlowPollsOnTheSystemClock() async throws {
        let client = FakeWebClient(["/login/oauth/access_token": [.json(200, granted)]])
        let flow = GitHubDeviceFlow(
            clientID: "Ov23liHubloo", client: client, webURL: URL(string: "https://github.test")!,
            apiURL: URL(string: "https://api.github.test")!)
        let challenge = GitHubDeviceChallenge(
            userCode: "ABCD-1234", verificationURI: URL(string: "https://github.com/login/device")!,
            interval: .milliseconds(10), expiresIn: .seconds(60), deviceCode: "dev-123",
            expiresAt: .now + .seconds(60))

        #expect(try await flow.authorize(challenge) == GitHubToken("gho_secret"))
    }

    @Test func theNotificationDispatcherFlushesOnTheSystemClock() async {
        let notifier = FakeNotifier()
        let dispatcher = NotificationDispatcher(
            window: .milliseconds(10), context: { NotificationContext() }, output: { notifier.outputs.append($0) })

        dispatcher.receive(change(agentSession(.working), agentSession(.waiting)))

        await eventually("the flush") { notifier.posted.count == 1 }
    }
}
