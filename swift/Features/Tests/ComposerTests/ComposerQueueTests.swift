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
            sessionID: Sessions.id, store: Sessions.store(session, items: items),
            commands: commands)
        return (model, commands)
    }

    /// A message of the user at position, waiting in the queue of the agent when queued.
    private func message(_ text: String, position: Int64, queued: Bool = true) -> Hubloo_V1_Item {
        var item = Hubloo_V1_Item()
        item.id = "itm_\(position)"
        item.sessionID = Sessions.id
        item.position = position
        item.userMessage = .with {
            $0.clientMessageID = "msg_\(position)"
            $0.text = text
            $0.queued = queued
        }
        return item
    }

    /// A session at work, its agent taking a first message, with three more waiting in its queue
    /// and an answer it wrote meanwhile.
    private var working: (ComposerModel, RecordingCommands) {
        model(
            Sessions.session(state: .working),
            items: [
                message("fais la liste", position: 1, queued: false), message("un", position: 2),
                Sessions.toolCall("Read", position: 3), message("deux", position: 4), message("trois", position: 5),
            ])
    }

    @Test func aMessageWrittenWhileTheAgentWorksReachesItAtOnce() async {
        let (model, commands) = model(Sessions.session(state: .working))

        model.text = "stop, stop everything"
        await model.submit()

        #expect(commands.commands == [.send("stop, stop everything", now: false)])
        #expect(model.text.isEmpty)
    }

    @Test func theMessagesWaitingAreListedInTheOrderTheyWereSent() {
        let (model, _) = working

        #expect(model.queuedMessages.map(\.text) == ["un", "deux", "trois"])
        #expect(model.queuedMessages.map(\.clientMessageID) == ["msg_2", "msg_4", "msg_5"])
        #expect(model.queuedMessages.map(\.id) == ["itm_2", "itm_4", "itm_5"])
    }

    @Test func aMessageWaitingIsSentNowWithoutStoppingTheTurn() async {
        let (model, commands) = working

        await model.sendNow(model.queuedMessages[1])

        #expect(commands.commands == [.sendNow("msg_4")], "the turn makes way for it, as Ctrl+Enter in Claude Code")
    }

    @Test func aServiceThatCannotSendNowStopsTheTurnForTheMessagesWaiting() async {
        let (model, commands) = working
        commands.lacksSendNow = true

        await model.sendNow(model.queuedMessages[1])
        commands.failsSendingNow = true
        await model.sendNow(model.queuedMessages[1])

        #expect(commands.commands == [.interrupt(queued: ["msg_2", "msg_4", "msg_5"])])
    }

    @Test func aStopNamesTheMessagesWaitingWhichComeNext() async {
        let (model, commands) = working

        await model.stop()

        #expect(commands.commands == [.interrupt(queued: ["msg_2", "msg_4", "msg_5"])])
    }

    @Test func aMessageWaitingIsRemovedFromTheQueue() async {
        let (model, commands) = working

        await model.remove(model.queuedMessages[0])

        #expect(commands.commands == [.withdraw("msg_2")])
        #expect(model.text.isEmpty)
    }

    @Test func aMessageWaitingIsEditedInTheComposerAfterWhatItHolds() async {
        let (model, commands) = working
        model.text = "et aussi"

        await model.edit(model.queuedMessages[2])

        #expect(commands.commands == [.withdraw("msg_5")])
        #expect(model.text == "et aussi\n\ntrois")
    }

    @Test func aMessageTheAgentTookFirstStaysWhereItIs() async {
        let (model, commands) = working
        commands.taken = ["msg_4"]

        await model.edit(model.queuedMessages[1])
        commands.failsWithdrawing = true
        await model.edit(model.queuedMessages[0])

        #expect(commands.commands == [.withdraw("msg_4")])
        #expect(model.text.isEmpty, "nothing comes back to edit: the agent has it")
    }

    @Test func aMessageAnotherAgentSentIsNeverTakenBack() async {
        var sent = message("The API changed.", position: 1)
        sent.userMessage.sender.name = "Hubloo"
        let (model, commands) = model(Sessions.session(state: .working), items: [sent])

        await model.edit(model.queuedMessages[0])
        await model.remove(model.queuedMessages[0])
        #expect(commands.commands.isEmpty)
        #expect(model.text.isEmpty)

        await model.stop()
        #expect(commands.commands == [.interrupt(queued: ["msg_1"])], "it still comes next after a stop")
    }

    @Test func noMessageWaitsOnceTheAgentTookThemAll() {
        let (model, _) = model(
            Sessions.session(), items: [message("un", position: 1, queued: false)])

        #expect(model.queuedMessages.isEmpty)
    }

    @Test func thePickerSwitchesTheModelAndTheEffortOfTheSession() async {
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(Sessions.session()),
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
            sessionID: Sessions.id, store: Sessions.store(Sessions.session()),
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
            commands: RecordingCommands())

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
