import Foundation
import Testing

// Testable, for the answer of the fake transport, which the app never builds.
@testable import Kit
@testable import ModuleViews

/// Recorded keeps what a fake receives, from any task.
private final class Recorded<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []

    var values: [Value] { lock.withLock { stored } }

    func append(_ value: Value) {
        lock.withLock { stored.append(value) }
    }
}

private struct FakeTransport: Transport {
    let requests = Recorded<HTTPRequest>()
    let status: Int

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        return HTTPResponse(status: status, headers: [:], body: Data())
    }
}

private struct Refused: Error {}

@MainActor @Suite struct ModuleActionsTests {
    private let push = ModuleAction(sessionID: "ses_01", moduleID: "git", actionID: "push")

    @Test func runsTheAction() async {
        let ran = Recorded<ModuleAction>()
        let actions = ModuleActions { ran.append($0) }
        await actions.perform(push)
        #expect(ran.values == [push])
        #expect(actions.running.isEmpty)
        #expect(actions.lastFailure == nil)
    }

    @Test func marksTheActionRunningUntilItEnds() async {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let actions = ModuleActions { _ in
            for await _ in gate { return }
        }
        actions.start(push)
        #expect(actions.isRunning(push))
        #expect(!actions.isRunning(ModuleAction(sessionID: "ses_01", moduleID: "git", actionID: "pull")))
        open.yield()
        open.finish()
        while actions.isRunning(push) { await Task.yield() }
        #expect(actions.running.isEmpty)
    }

    @Test func ignoresAClickWhileTheActionRuns() async {
        let ran = Recorded<ModuleAction>()
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let actions = ModuleActions { action in
            ran.append(action)
            for await _ in gate { return }
        }
        actions.start(push)
        actions.start(push)
        await actions.perform(push)
        open.yield()
        open.finish()
        while actions.isRunning(push) { await Task.yield() }
        #expect(ran.values == [push])
    }

    @Test func recordsAFailure() async {
        let actions = ModuleActions { _ in throw Refused() }
        await actions.perform(push)
        #expect(actions.lastFailure?.action == push)
        #expect(actions.lastFailure?.error is Refused)
        #expect(actions.running.isEmpty)
    }

    @Test func forgetsTheFailureOnceTheActionSucceeds() async {
        let attempts = Recorded<ModuleAction>()
        let actions = ModuleActions { action in
            attempts.append(action)
            if attempts.values.count == 1 { throw Refused() }
        }
        await actions.perform(push)
        #expect(actions.lastFailure != nil)
        await actions.perform(push)
        #expect(actions.lastFailure == nil)
    }

    @Test func forgetsTheFailureAsSoonAsAnActionStarts() async {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let attempts = Recorded<ModuleAction>()
        let actions = ModuleActions { action in
            attempts.append(action)
            if attempts.values.count == 1 { throw Refused() }
            for await _ in gate { return }
        }
        await actions.perform(push)
        #expect(actions.lastFailure != nil)
        actions.start(push)
        #expect(actions.lastFailure == nil)
        open.finish()
        while actions.isRunning(push) { await Task.yield() }
    }

    @Test func postsTheActionToTheServiceOfTheMachine() async {
        let transport = FakeTransport(status: 200)
        let actions = ModuleActions(client: ServiceClient(transport: transport))
        await actions.perform(push)
        #expect(transport.requests.values.map(\.method) == ["POST"])
        #expect(transport.requests.values.map(\.path) == ["/v1/sessions/ses_01/modules/git/actions/push"])
        #expect(actions.lastFailure == nil)
    }

    @Test func recordsTheErrorOfTheService() async {
        let actions = ModuleActions(client: ServiceClient(transport: FakeTransport(status: 404)))
        await actions.perform(push)
        #expect((actions.lastFailure?.error as? APIError)?.status == 404)
    }

    @Test func explainsTheFailureOfThatActionOnly() async {
        let refused = APIError(status: 404, code: "ACTION_NOT_FOUND", message: "no such action")
        let actions = ModuleActions { _ in throw refused }
        let pull = ModuleAction(sessionID: "ses_01", moduleID: "git", actionID: "pull")
        #expect(actions.failureHelp(push) == nil)

        await actions.perform(push)

        #expect(actions.failureHelp(push) == "Failed: no such action")
        #expect(actions.failureHelp(pull) == nil)
    }

    @Test func explainsAFailureWithoutMessageInOneWord() async {
        let actions = ModuleActions { _ in throw Refused() }
        await actions.perform(push)
        #expect(actions.failureHelp(push) == "Failed")
    }
}
