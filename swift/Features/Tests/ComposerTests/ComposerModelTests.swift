import Composer
import Kit
import Testing

@MainActor
@Suite struct ComposerModelTests {
    private func model(
        _ session: Hubloo_V1_Session, items: [Hubloo_V1_Item] = []
    ) -> (ComposerModel, RecordingCommands) {
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(session, items: items), outbox: ComposerOutbox(),
            commands: commands)
        return (model, commands)
    }

    @Test func sendsTheTrimmedTextAndClearsIt() async {
        let (model, commands) = model(Sessions.session())
        model.text = "  passe l'auth en middleware \n"
        await model.submit()
        #expect(commands.commands == [.send("passe l'auth en middleware", now: false)])
        #expect(model.text.isEmpty)
    }

    @Test func sendsNothingBlank() async {
        let (model, commands) = model(Sessions.session())
        model.text = "   "
        await model.submit()
        #expect(commands.commands.isEmpty)
    }

    @Test func aMessageTheServiceRefusesGoesBackToTheComposer() async {
        let (model, commands) = model(Sessions.session())
        commands.failsSending = true
        model.text = "bonjour"
        await model.submit()
        #expect(model.text == "bonjour")
    }

    @Test func whileTheAgentWorksAMessageWaitsInTheOutbox() async {
        let (model, commands) = model(Sessions.session(state: .working))
        model.text = "et ajoute des tests e2e"
        await model.submit()
        #expect(commands.commands.isEmpty)
        #expect(model.queuedMessages.map(\.text) == ["et ajoute des tests e2e"])
    }

    @Test func theRoundButtonStopsTheAgentWhenNothingIsWritten() async {
        let (model, commands) = model(Sessions.session(state: .working))
        #expect(model.showsStop)
        model.text = "x"
        #expect(!model.showsStop)
        model.text = ""
        await model.pressRoundButton()
        #expect(commands.commands == [.interrupt])
    }

    @Test func escapeStopsTheAgentAndSendsWhatWaits() async {
        let (model, commands) = model(Sessions.session(state: .working))
        model.text = "plus tard"
        await model.submit()
        #expect(await model.escape())
        #expect(commands.commands == [.interrupt, .send("plus tard", now: false)])
        #expect(model.queuedMessages.isEmpty)
    }

    @Test func escapeTwiceStartsTheRewind() async {
        let (model, _) = model(Sessions.session())
        var rewinds = 0
        model.onRewind = { rewinds += 1 }
        let start = ContinuousClock.now
        #expect(!(await model.escape(at: start)))
        #expect(await model.escape(at: start + .milliseconds(200)))
        #expect(rewinds == 1)
    }

    @Test func theEscapeThatClosedAListIsNotTheFirstOfADoublePress() async {
        let items = [Sessions.toolCall("Skill", input: #"{"skill":"review"}"#)]
        let (model, _) = model(Sessions.session(), items: items)
        var rewinds = 0
        model.onRewind = { rewinds += 1 }
        model.text = "/re"
        let start = ContinuousClock.now
        #expect(await model.escape(at: start))
        #expect(model.suggestions.isEmpty)
        _ = await model.escape(at: start + .milliseconds(100))
        #expect(rewinds == 0)
    }

    @Test func theEscapeThatClosedAPlanRevisionIsNotTheFirstOfADoublePress() async {
        let session = Sessions.session(permission: ("ExitPlanMode", #"{"plan":"1. a"}"#))
        let (model, _) = model(session)
        var rewinds = 0
        model.onRewind = { rewinds += 1 }
        if let prompt = model.prompt { await model.answer(prompt, with: .revise) }
        let start = ContinuousClock.now
        #expect(await model.escape(at: start))
        #expect(model.prompt != nil)
        _ = await model.escape(at: start + .milliseconds(100))
        #expect(rewinds == 0)
    }

    @Test func shiftTabSwitchesToTheNextMode() async {
        let (model, commands) = model(Sessions.session(mode: "plan"))
        await model.cycleMode()
        #expect(commands.commands == [.update(title: nil, model: nil, effort: nil, mode: "acceptEdits")])
    }

    @Test func aToolToAllowReplacesTheComposer() async {
        let session = Sessions.session(permission: ("Bash", #"{"command":"rm -rf build"}"#))
        let (model, commands) = model(session)
        let prompt = try? #require(model.prompt)
        #expect(prompt?.subject == "rm -rf build")
        if let prompt { await model.answer(prompt, with: .always) }
        #expect(commands.commands == [.answer(requestID: "req_1", allow: true, always: true, message: "")])
    }

    @Test func modifyingAPlanSendsWhatToChangeAsTheRefusal() async {
        let session = Sessions.session(permission: ("ExitPlanMode", #"{"plan":"1. a\n2. b"}"#))
        let (model, commands) = model(session)
        guard let prompt = model.prompt else {
            Issue.record("no prompt")
            return
        }
        await model.answer(prompt, with: .revise)
        #expect(model.prompt == nil)
        model.text = "sans la migration"
        await model.submit()
        #expect(
            commands.commands == [
                .answer(requestID: "req_1", allow: false, always: false, message: "sans la migration")
            ])
    }

    @Test func atOpensTheFilesOfTheSessionAndCompletesTheWholePath() {
        let items = [Sessions.toolCall("Read", input: #"{"file_path":"/repo/src/auth.ts"}"#)]
        let (model, _) = model(Sessions.session(), items: items)
        model.text = "regarde @au"
        #expect(model.suggestions.map(\.name) == ["@auth.ts"])
        #expect(model.moveSelection(by: 1))
        if let first = model.suggestions.first { model.accept(first) }
        #expect(model.text == "regarde @/repo/src/auth.ts ")
        #expect(model.suggestions.isEmpty)
    }

    @Test func returnPicksTheHighlightedSuggestion() async {
        let items = [Sessions.toolCall("Skill", input: #"{"skill":"review"}"#)]
        let (model, commands) = model(Sessions.session(), items: items)
        model.text = "/re"
        await model.submit()
        #expect(model.text == "/review ")
        #expect(commands.commands.isEmpty)
    }
}
