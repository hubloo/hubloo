import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import Shell

/// The agents of an execution in the sidebar of the window: one row, then their own list.
@MainActor @Suite(.serialized) struct ExecutionLevelTests {
    private func session(_ id: String, _ role: Hubloo_V1_TaskRole = .unspecified, of taskID: String = "")
        -> Hubloo_V1_Session
    {
        var session = PreviewFixtures.session(id, "Title \(id)", cwd: "/dev/app", state: .waiting, now: .now)
        session.taskID = taskID
        session.taskRole = role
        return session
    }

    @Test func theKeysStepThroughWhatTheSidebarLists() async throws {
        let app = await TaskWindow(
            sessions: [session("a"), session("lead", .orchestrator, of: "share"), session("dev", .worker, of: "dev")],
            executed: true)
        app.navigation.open("a")
        try await app.settle { Set($0.navigation.visibleSessionIDs) == ["a", "lead"] }

        // The row stands for the chat of its agents that is open.
        app.navigation.open("dev")
        try await app.settle { Set($0.navigation.visibleSessionIDs) == ["a", "dev"] }

        app.navigation.openExecutions[.inProgress] = "share"
        try await app.settle { $0.navigation.visibleSessionIDs == ["lead", "dev"] }

        app.navigation.sidebarMode = .recents
        try await app.settle { Set($0.navigation.visibleSessionIDs) == ["a", "dev"] }
    }
}
