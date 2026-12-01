import Composer
import DesignSystem
import FeatureCore
import Kit
import Testing

/// The commands of the composer around its waiting messages, its menus and its lists.
@MainActor
@Suite struct ComposerQueueTests {
    private func model(
        _ session: Hubloo_V1_Session, items: [Hubloo_V1_Item] = []
    ) -> (ComposerModel, RecordingCommands) {
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(session, items: items), outbox: ComposerOutbox(),
            commands: commands)
        return (model, commands)
    }

    @Test func aWaitingMessageIsSentNowOrCancelled() async {
        let (model, commands) = model(Sessions.session(state: .working))
        for text in ["un", "deux", "trois"] {
            model.text = text
            await model.submit()
        }
        #expect(model.queuedMessages.map(\.text) == ["un", "deux", "trois"])

        model.cancel(model.queuedMessages[0])
        await model.sendNow(model.queuedMessages[1])

        #expect(commands.commands == [.send("trois", now: true)])
        #expect(model.queuedMessages.map(\.text) == ["deux"])
    }

    @Test func thePickerSwitchesTheModelAndTheEffortOfTheSession() async {
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(Sessions.session()), outbox: ComposerOutbox(),
            commands: commands, catalog: ListedModels(["claude-opus-5-5", "claude-sonnet-5"]))
        await model.choose(.model("claude-sonnet-5"))
        await model.choose(.effort("high"))
        #expect(
            commands.commands == [
                .update(title: nil, model: "claude-sonnet-5", effort: nil, mode: nil),
                .update(title: nil, model: nil, effort: "high", mode: nil),
            ])
        #expect(model.model == "claude-opus-5-5", "the session shows the model the service holds")
    }

    @Test func aModelSwitchedToShowsTheEffortItRunsNotTheOneLeft() async {
        let catalog = ListedModels(["claude-opus-5-5", "claude-sonnet-5"], running: "xhigh")
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(Sessions.session()), outbox: ComposerOutbox(),
            commands: RecordingCommands(), catalog: catalog)
        #expect(model.selection.shownEffort == "xhigh")
        catalog.running = nil

        await model.choose(.model("claude-sonnet-5"))

        #expect(catalog.reloads == 1, "the machine is asked again at once")
        #expect(model.runningEffort == nil, "the effort of the model left is no longer shown")
        catalog.running = "medium"
        await model.choose(.model("claude-sonnet-5"))
        #expect(model.runningEffort == "medium")
        await model.choose(.effort("low"))
        #expect(catalog.reloads == 2, "an effort the session names asks nothing")
    }

    @Test func theWindowShownIsTheOneTheLastTurnReported() {
        var ended = Hubloo_V1_Item()
        ended.id = "itm_end"
        ended.sessionID = Sessions.id
        ended.position = 4
        ended.turnEnded = .with { $0.contextWindow = 1_000_000 }
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(Sessions.session(), items: [ended]),
            outbox: ComposerOutbox(), commands: RecordingCommands())

        #expect(model.selection.summary == .known("Opus 5.5 · 1M"))
    }

    @Test func followingTheConfigOfClaudeCodeClearsBothAtOnce() async {
        var session = Sessions.session()
        session.settings.effort = "high"
        let (model, commands) = model(session)
        await model.choose(.follow(true))
        await model.choose(.effort(model.effort))
        #expect(
            commands.commands == [.update(title: nil, model: "", effort: "", mode: nil)],
            "one command, and none for a value the session names already")
    }

    @Test func theEntryUnderThePointerIsTheOneReturnPicks() async throws {
        let items = [
            Sessions.toolCall("Read", input: #"{"file_path":"/repo/api.ts"}"#, position: 1),
            Sessions.toolCall("Read", input: #"{"file_path":"/repo/app.ts"}"#, position: 2),
        ]
        let (model, commands) = model(Sessions.session(), items: items)
        model.text = "@ap"
        await model.refreshSuggestions()
        try #require(model.suggestions.count == 2)
        let last = model.suggestions[1]

        model.highlight(last.id)
        await model.submit()

        #expect(model.text == "@\(last.id) ")
        #expect(commands.commands.isEmpty)
    }

    @Test func theHighlightGoesRoundTheListBothWays() async throws {
        let items = [
            Sessions.toolCall("Read", input: #"{"file_path":"/repo/api.ts"}"#, position: 1),
            Sessions.toolCall("Read", input: #"{"file_path":"/repo/app.ts"}"#, position: 2),
        ]
        let (model, _) = model(Sessions.session(), items: items)
        #expect(!model.moveSelection(by: 1), "no list is open")
        model.text = "@ap"
        await model.refreshSuggestions()
        try #require(model.suggestions.count == 2)
        #expect(model.selectedSuggestionID == model.suggestions[0].id)

        #expect(model.moveSelection(by: -1))
        #expect(model.selectedSuggestionID == model.suggestions[1].id)
        #expect(model.moveSelection(by: 1))
        #expect(model.selectedSuggestionID == model.suggestions[0].id)
    }
}
