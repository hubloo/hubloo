import Foundation
import Synchronization
import Testing

@testable import Kit

private func gitEvent(_ seq: Int64, branch: String, sessionID: String = "ses_1") -> SyncUpdate {
    .event(
        .with {
            $0.seq = seq
            $0.git = .with {
                $0.sessionID = sessionID
                $0.isRepo = true
                $0.branch = branch
                $0.projectID = "prj_1"
            }
        })
}

private func projectEvent(_ seq: Int64, _ id: String, name: String) -> SyncUpdate {
    .event(
        .with {
            $0.seq = seq
            $0.project = .with {
                $0.id = id
                $0.name = name
                $0.remote = "github.com/hubloo/\(name)"
            }
        })
}

/// withGit is session answered with a git state on branch.
private func withGit(_ session: Hubloo_V1_Session, branch: String = "main") -> Hubloo_V1_Session {
    var session = session
    session.git = .with {
        $0.sessionID = session.id
        $0.cwd = "/Users/me/api"
        $0.isRepo = true
        $0.branch = branch
        $0.projectID = "prj_1"
    }
    return session
}

extension StoreTests {
    @Test func keepsTheLatestGitStateOfASession() async {
        let store = await storeWithSession()

        store.apply(gitEvent(2, branch: "feat"), from: "m1")
        store.apply(gitEvent(3, branch: "fix"), from: "m1")

        #expect(store.gitState(for: "ses_1")?.branch == "fix")
        #expect(store.gitState(for: "ses_2") == nil)
        #expect(store.cursors["m1"] == 3)
        await store.disconnect(machine: "m1")
    }

    @Test func keepsTheGitStateTheServiceAnswersWithASession() async {
        let store = await storeWithSession()
        var answered = session("ses_2")
        answered.git = .with {
            $0.cwd = "/Users/me/Desktop/kit"
            $0.isRepo = false
        }

        store.apply(.reload(sessions: [session("ses_1"), answered], cursor: 9), from: "m1")

        #expect(store.gitState(for: "ses_2")?.isRepo == false, "placed before any git event")
        #expect(store.gitState(for: "ses_2")?.sessionID == "ses_2")
        #expect(store.gitState(for: "ses_2")?.cwd == "/Users/me/Desktop/kit")
        #expect(store.session("ses_2")?.hasGit == false, "held once, by the git states")
        await store.disconnect(machine: "m1")
    }

    @Test func aReloadTellsOnlyTheSessionsThatChanged() async {
        let store = Store(sleep: sleeper.sleep)
        store.apply(.reload(sessions: [withGit(session("ses_1")), withGit(session("ses_2"))], cursor: 5), from: "m1")
        let stream = store.sessionChanges()

        store.apply(
            .reload(sessions: [withGit(session("ses_1")), withGit(session("ses_2", updated: 6))], cursor: 6),
            from: "m1")
        store.apply(sessionEvent(7, session("ses_3")), from: "m1")

        let changes = await next(2, of: stream)
        #expect(changes.map(\.sessionID) == ["ses_2", "ses_3"])
    }

    @Test func aReloadKeepsTheGitStateItAnswersWhenItChanged() {
        let store = Store(sleep: sleeper.sleep)
        store.apply(.reload(sessions: [withGit(session("ses_1"), branch: "main")], cursor: 5), from: "m1")

        store.apply(.reload(sessions: [withGit(session("ses_1"), branch: "feat")], cursor: 6), from: "m1")

        #expect(store.gitState(for: "ses_1")?.branch == "feat")
    }

    @Test func anAnswerReadAfterAGitEventKeepsItsState() async throws {
        let http = FakeHTTPTransport()
        let store = Store(sleep: sleeper.sleep)
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        http.on(
            "GET", "/v1/sessions/ses_old",
            answer: Hubloo_V1_GetSessionResponse.with {
                $0.session = withGit(session("ses_old", updated: 1, archived: true), branch: "feat")
            })

        // The stream tells the branch fix, then the service, asked after it, answers feat: the fresher.
        store.apply(gitEvent(8, branch: "fix", sessionID: "ses_old"), from: "m1")
        try await store.fetchSession("ses_old")

        #expect(store.gitState(for: "ses_old")?.branch == "feat")
        await store.disconnect(machine: "m1")
    }

    @Test func anAnswerReadBeforeAGitEventLeavesTheEventsState() async throws {
        let http = FakeHTTPTransport()
        let store = Store(sleep: sleeper.sleep)
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        store.cursors["m1"] = 7
        let answer = Hubloo_V1_GetSessionResponse.with {
            $0.session = withGit(session("ses_old", updated: 1, archived: true), branch: "feat")
        }
        let body = try answer.serializedData()
        let gate = AnswerGate()
        http.on("GET", "/v1/sessions/ses_old") { _ in
            gate.hold()
            return HTTPResponse(status: 200, headers: [:], body: body)
        }

        // The service reads the branch feat; the stream tells the branch fix before the answer lands.
        let fetch = Task { try await store.fetchSession("ses_old") }
        while !gate.isHeld { await Task.yield() }
        store.apply(gitEvent(8, branch: "fix", sessionID: "ses_old"), from: "m1")
        gate.release()
        _ = try await fetch.value

        #expect(store.gitState(for: "ses_old")?.branch == "fix")
        await store.disconnect(machine: "m1")
    }

    @Test func leavesTheGitStateOfASessionTheStreamSendsWithoutIt() async {
        let store = await storeWithSession()
        store.apply(gitEvent(2, branch: "feat"), from: "m1")

        store.apply(sessionEvent(3, session("ses_1", updated: 5)), from: "m1")

        #expect(store.gitState(for: "ses_1")?.branch == "feat")
        await store.disconnect(machine: "m1")
    }

    @Test func forgetsTheGitStateOfASessionThatLeft() async {
        let store = await storeWithSession()
        store.apply(gitEvent(2, branch: "feat"), from: "m1")

        store.apply(.reload(sessions: [], cursor: 9), from: "m1")

        #expect(store.gitState(for: "ses_1") == nil)
        await store.disconnect(machine: "m1")
    }

    @Test func keepsTheProjectsOfEachMachine() async {
        let store = await storeWithSession()

        store.apply(projectEvent(2, "prj_2", name: "web"), from: "m1")
        store.apply(projectEvent(3, "prj_1", name: "api"), from: "m1")
        store.apply(projectEvent(4, "prj_1", name: "api-renamed"), from: "m1")
        store.apply(projectEvent(5, "prj_9", name: "other"), from: "m2")

        #expect(store.projects(of: "m1").map(\.name) == ["api-renamed", "web"])
        #expect(store.project("prj_9", of: "m2")?.name == "other")
        #expect(store.project("prj_9", of: "m1") == nil)
        await store.disconnect(machine: "m1")
        #expect(store.projects(of: "m1").isEmpty)
        #expect(store.projects(of: "m2").map(\.id) == ["prj_9"])
    }
}

/// AnswerGate holds an answer of the fake service until released.
private final class AnswerGate: Sendable {
    private let state = Mutex((held: false, released: false))

    var isHeld: Bool { state.withLock { $0.held } }

    func hold() {
        state.withLock { $0.held = true }
        while !state.withLock({ $0.released }) { usleep(1_000) }
    }

    func release() { state.withLock { $0.released = true } }
}
