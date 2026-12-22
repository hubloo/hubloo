import Testing

@testable import Kit

private func task(
    _ id: String, under parent: String = "", folders: [String] = [], waits: [String] = [],
    status: Hubloo_V1_TaskStatus = .todo
) -> Hubloo_V1_Task {
    .with {
        $0.id = id
        $0.parentID = parent
        $0.title = id
        $0.status = status
        $0.waitsForIds = waits
        $0.folders = folders.map { path in .with { $0.path = path } }
    }
}

@Suite struct ShownTitleTests {
    @Test func onlyTheTitlesTheServiceGivesAreTranslated() throws {
        func session(_ title: String, _ role: Hubloo_V1_TaskRole) -> Hubloo_V1_Session {
            .with {
                $0.title = title
                $0.taskRole = role
            }
        }
        #expect(session("Orchestrator", .orchestrator).shownTitle == "Orchestrator", "the English of the code")
        #expect(session("My conductor", .orchestrator).shownTitle == "My conductor")
        #expect(session("Orchestrator", .chat).shownTitle == "Orchestrator")
        #expect(session("Reviewer", .reviewer).shownTitle == "Reviewer")
    }
}

@Suite struct TaskTreeTests {
    private let tree = TaskTree([
        task("share", folders: ["/api"]), task("other"),
        task("design", under: "share", status: .done), task("dev", under: "share", waits: ["design"]),
        task("routes", under: "dev", folders: ["/api"]),
        task("screen", under: "dev", folders: ["/app"], waits: ["routes", "gone"]),
    ])

    @Test func placesTheTasksInTheirOrder() {
        #expect(tree.top.map(\.id) == ["share", "other"])
        #expect(tree.subtasks(of: "share").map(\.id) == ["design", "dev"])
        #expect(tree.under("share").map(\.id) == ["design", "dev", "routes", "screen"])
        #expect(tree.path(to: "screen").map(\.id) == ["share", "dev"])
        #expect(tree.path(to: "share").isEmpty)
        #expect(tree.task("gone") == nil)
    }

    @Test func gathersTheFoldersOfWhatIsUnderATask() {
        #expect(tree.folders(of: "share").map(\.path) == ["/api", "/app"])
        #expect(tree.folders(of: "design").isEmpty)
        #expect(tree.folders(of: "gone").isEmpty)
    }

    @Test func aTaskWaitsForThoseNotDone() {
        #expect(tree.waits(of: "dev").isEmpty)
        #expect(tree.waits(of: "screen").map(\.id) == ["routes"])
    }
}
