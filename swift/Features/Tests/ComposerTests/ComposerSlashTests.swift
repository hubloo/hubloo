import Composer
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

/// The "/" list opens as "/" is typed, on the commands known: it never waits for the machine, which
/// may start an agent to list them.
@MainActor
@Suite struct ComposerSlashTests {
    /// Answers the commands of sessionID with names.
    private func answerCommands(_ names: [String], of sessionID: String = Sessions.id, on transport: FakeTransport) {
        transport.on(
            "GET", "/v1/sessions/\(sessionID)/commands",
            answer: Hubloo_V1_ListCommandsResponse.with {
                $0.commands = names.map { name in .with { $0.name = name } }
            })
    }

    private func commandRequests(of sessionID: String, on transport: FakeTransport) -> Int {
        transport.requests.filter { $0.path == "/v1/sessions/\(sessionID)/commands" }.count
    }

    @Test func theComposerAsksForTheCommandsAsItShows() async {
        let transport = FakeTransport()
        answerCommands(["review"], on: transport)
        let store = await Store.connected(
            machine: PreviewFixtures.machineID, transport: transport, sessions: [Sessions.session()])
        let model = ComposerModel(sessionID: Sessions.id, store: store, commands: RecordingCommands())

        await model.loadCommands()
        model.text = "/"
        await model.refreshSuggestions()

        #expect(model.suggestions.map(\.name) == ["/review"])
        #expect(commandRequests(of: Sessions.id, on: transport) == 1)
    }

    @Test func aSlashInANewFolderOpensOnTheCommandsOfTheMachineWithoutWaiting() async throws {
        let transport = FakeTransport()
        answerCommands(["review"], on: transport)
        var elsewhere = PreviewFixtures.session("ses_2", "New folder", cwd: "/worktree", state: .waiting)
        elsewhere.settings = Sessions.session().settings
        let store = await Store.connected(
            machine: PreviewFixtures.machineID, transport: transport, sessions: [Sessions.session(), elsewhere])
        await store.refreshCommands(for: Sessions.id)
        answerCommands(["review", "deploy"], of: "ses_2", on: transport)

        let slash = try #require(SuggestionTrigger.detect(in: "/"))
        let shown = await SessionSuggestionSource(store: store).suggestions(for: slash, in: "ses_2")
        #expect(shown.map(\.name) == ["/review"])
        #expect(commandRequests(of: "ses_2", on: transport) == 0, "the list opens before the machine is asked")

        let model = ComposerModel(sessionID: "ses_2", store: store, commands: RecordingCommands())
        model.text = "/"
        await model.refreshSuggestions()
        #expect(model.suggestions.map(\.name) == ["/review", "/deploy"], "the commands of the folder follow")
        #expect(commandRequests(of: "ses_2", on: transport) == 1)
    }
}
