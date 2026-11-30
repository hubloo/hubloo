import Foundation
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
