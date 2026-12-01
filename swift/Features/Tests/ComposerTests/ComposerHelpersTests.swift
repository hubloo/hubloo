import DesignSystem
import FeatureCore
import Foundation
import Kit
import Testing

@testable import Composer

@Suite struct PermissionPromptTests {
    private func prompt(_ tool: String, _ input: String) -> PermissionPrompt {
        var request = Hubloo_V1_PermissionRequest()
        request.requestID = "req"
        request.toolName = tool
        request.inputJson = input
        return PermissionPrompt(request)
    }

    @Test func aCommandIsAskedWithItsCode() {
        let prompt = prompt("Bash", #"{"command":"npm test"}"#)
        #expect(prompt.kind == .tool)
        #expect(prompt.question == "Exécuter cette commande ?")
        #expect(prompt.subject == "npm test")
        #expect(prompt.isCode)
    }

    @Test func aPlanIsSummedUpByItsTitleAndItsSteps() {
        let prompt = prompt("ExitPlanMode", #"{"plan":"Rate limit sur /login\n1. a\n2. b\n3. c\n4. d"}"#)
        #expect(prompt.kind == .plan)
        #expect(prompt.subject == "Rate limit sur /login · 4 étapes")
    }

    @Test func questionsAreReadFromWhatTheServiceCarries() {
        var request = Hubloo_V1_PermissionRequest()
        request.kind = .question
        request.questions = [
            .with {
                $0.header = "Base"
                $0.question = "Quelle base ?"
                $0.multiSelect = true
                $0.options = [
                    .with {
                        $0.label = "SQLite"
                        $0.description_p = "Un fichier"
                    }
                ]
            }
        ]
        let expected = DockQuestion(
            id: 0, header: "Base", question: "Quelle base ?",
            options: [DockQuestion.Option(label: "SQLite", description: "Un fichier")], isMultiSelect: true)
        #expect(PermissionPrompt(request).kind == .questions([expected]))
    }

    @Test func questionsAreReadFromTheInputOfAServiceThatDoesNotCarryThem() {
        let input =
            #"{"questions":[{"header":"Base","question":"Quelle base ?","multiSelect":true,"options":[{"label":"SQLite"},{"label":"Postgres"}]}]}"#
        guard case .questions(let questions) = prompt("AskUserQuestion", input).kind else {
            Issue.record("no questions")
            return
        }
        #expect(questions.map(\.question) == ["Quelle base ?"])
        #expect(questions.first?.options.map(\.label) == ["SQLite", "Postgres"])
        #expect(questions.first?.isMultiSelect == true)
    }

    @Test func aPlanIsReadFromWhatTheServiceCarries() {
        var request = Hubloo_V1_PermissionRequest()
        request.kind = .plan
        request.plan = "Cache\n1. a\n2. b"
        #expect(PermissionPrompt(request).subject == "Cache · 2 étapes")
    }

    @Test func anMCPToolIsNamedWithItsServer() {
        #expect(prompt("mcp__github__create_pull_request", "{}").question == "Utiliser github · create_pull_request ?")
    }

    @Test func aMalformedInputAsksWithoutSubject() {
        #expect(prompt("Bash", "not json").subject == nil)
    }

    @Test func eachToolOfFilesAndOfTheWebAsksWithItsSubject() {
        let write = prompt("Write", #"{"path":"/repo/new.ts"}"#)
        #expect(write.question == "Créer ce fichier ?")
        #expect(write.subject == "/repo/new.ts")
        let edit = prompt("NotebookEdit", #"{"notebook_path":"/repo/a.ipynb"}"#)
        #expect(edit.question == "Modifier ce fichier ?")
        #expect(edit.subject == "/repo/a.ipynb")
        #expect(prompt("MultiEdit", #"{"file_path":"/repo/b.ts"}"#).subject == "/repo/b.ts")
        let fetch = prompt("WebFetch", #"{"url":"https://example.com"}"#)
        #expect(fetch.question == "Ouvrir cette page ?")
        #expect(fetch.isCode)
        let search = prompt("WebSearch", #"{"query":"swift testing"}"#)
        #expect(search.question == "Chercher sur le web ?")
        #expect(search.subject == "swift testing")
        #expect(!search.isCode, "a query reads as text")
    }
}

@Suite struct PlanOutlineTests {
    @Test func readsTheTitleAndTheNumberedSteps() {
        let outline = PlanOutline(markdown: "## Plan :\n1. Ajouter `x`\n2) Tester\n- Nettoyer")
        #expect(outline.title == "Plan")
        #expect(outline.steps == ["Ajouter `x`", "Tester", "Nettoyer"])
    }

    @Test func aPlanWithoutListIsOneStep() {
        let outline = PlanOutline(markdown: "Tout refaire")
        #expect(outline.title == nil)
        #expect(outline.steps == ["Tout refaire"])
    }
}

@Suite struct SettingsMenusTests {
    @Test func modelsAreNamedByFamilyAndVersion() {
        #expect(ModelNaming.choice(for: "claude-opus-5-5").title == "Opus 5.5")
        #expect(ModelNaming.choice(for: "claude-sonnet-4-5-20250929").title == "Sonnet 4.5")
        #expect(ModelNaming.choice(for: "gpt").title == "Gpt")
        #expect(ModelNaming.choice(for: "gpt").provider == "Autres")
    }

    @Test func theMenuGoesFromTheMostCapableFamilyAndTheNewestVersion() {
        let ids = [
            "claude-sonnet-5", "claude-opus-5", "local-1", "claude-opus-5-5", "claude-fable-5", "claude-opus-5-10",
        ]
        let options = SessionSettingsMenus.modelOptions(ModelNaming.choices(ids: ids + [""]), current: "claude-opus-5")
        #expect(options.first?.id == "", "the settings of Claude Code come first")
        #expect(
            options.dropFirst().map(\.title) == ["Fable 5", "Opus 5.10", "Opus 5.5", "Opus 5", "Sonnet 5", "Local 1"])
        #expect(options.dropFirst().map(\.section) == ["Claude", "Claude", "Claude", "Claude", "Claude", "Autres"])
        #expect(options[2].group == "Opus")
    }

    @Test func theCurrentModelIsAlwaysInTheMenu() {
        #expect(
            SessionSettingsMenus.modelOptions([], current: "claude-haiku-5-5").dropFirst().map(\.title) == ["Haiku 5.5"]
        )
    }

    @Test func noEntryLeavesASettingToADefault() {
        #expect(SessionSettingsMenus.modelOptions([], current: "").map(\.title) == ["Claude Code config"])
        #expect(
            SessionSettingsMenus.effortOptions(current: "").map(\.title) == [
                "Claude Code config", "Low", "Medium", "High", "XHigh", "Max",
            ])
        #expect(
            SessionSettingsMenus.effortOptions(current: "xhigh").dropFirst().map(\.title) == [
                "Low", "Medium", "High", "XHigh", "Max",
            ])
        #expect(SessionSettingsMenus.mode("") == .default, "the agent starts in Demander when given no mode")
    }

    @Test func shiftTabGoesRoundWithoutBypass() {
        #expect(SessionSettingsMenus.mode(after: .auto) == .plan)
        #expect(SessionSettingsMenus.mode(after: .default) == .auto)
        #expect(SessionSettingsMenus.mode(after: .bypassPermissions) == .auto)
        #expect(
            SessionSettingsMenus.modeOptions.map(\.title) == [
                "Auto", "Plan", "Accepter les modifs", "Demander", "Bypass permissions",
            ])
    }
}

@Suite struct SuggestionTriggerTests {
    @Test func aSlashOpensTheCommandsOnlyAtTheStart() {
        #expect(SuggestionTrigger.detect(in: "/rev")?.kind == .command)
        #expect(SuggestionTrigger.detect(in: "/rev x") == nil)
        #expect(SuggestionTrigger.detect(in: "a /rev") == nil)
    }

    @Test func anAtOpensTheFilesInTheLastWord() {
        let trigger = SuggestionTrigger.detect(in: "lis @src/ro")
        #expect(trigger?.kind == .file)
        #expect(trigger?.query == "src/ro")
        #expect(trigger?.complete("lis @src/ro", with: "@src/routes.ts") == "lis @src/routes.ts ")
        #expect(SuggestionTrigger.detect(in: "a@b") == nil)
    }
}

@Suite struct ComposerSmallTests {
    @Test func escapeTwiceInTheWindowIsADoublePress() {
        var tracker = EscapeTracker(window: .milliseconds(400))
        let start = ContinuousClock.now
        #expect(tracker.press(at: start) == .single)
        #expect(tracker.press(at: start + .milliseconds(300)) == .double)
        #expect(tracker.press(at: start + .milliseconds(400)) == .single)
        #expect(tracker.press(at: start + .seconds(2)) == .single)
    }

    @Test func activitiesReadAsTheirLine() {
        var activity = Hubloo_V1_Activity()
        activity.phase = .receiving
        activity.outputTokens = 684
        #expect(ActivityReading(activity)?.detail == .received(684))
        activity.phase = .stalled
        #expect(ActivityReading(activity)?.isStalled == true)
        #expect(ActivityReading(activity)?.phase == .waiting)
        activity.phase = .idle
        #expect(ActivityReading(activity) == nil)
    }

    @Test func eachPhaseOfTheAgentReadsWithItsDetail() {
        var activity = Hubloo_V1_Activity()
        activity.phase = .thinking
        activity.outputTokens = 12
        #expect(ActivityReading(activity)?.phase == .thinking)
        #expect(ActivityReading(activity)?.detail == nil)
        activity.phase = .sending
        #expect(ActivityReading(activity)?.detail == nil, "nothing sent yet")
        activity.inputTokens = 3_200
        #expect(ActivityReading(activity)?.detail == .sent(3_200))
        activity.phase = .tool
        #expect(ActivityReading(activity)?.detail == nil, "a tool not named yet")
        activity.tool = "Bash"
        #expect(ActivityReading(activity)?.phase == .tool)
        #expect(ActivityReading(activity)?.detail == .text("Bash"))
        #expect(ActivityReading(activity)?.isStalled == false)
        activity.phase = .unspecified
        #expect(ActivityReading(activity) == nil)
    }

    @Test func onlyAStartingOrWorkingAgentIsBusy() {
        #expect(SessionActivity.isBusy(.working))
        #expect(SessionActivity.isBusy(.starting))
        for state in [Hubloo_V1_SessionState.waiting, .done, .failed, .interrupted, .unspecified] {
            #expect(!SessionActivity.isBusy(state))
        }
    }

    @Test func attachmentsAreMentionedAfterTheText() {
        #expect(Attachments.appending(["/a.png"], to: "vois") == "vois @/a.png ")
        #expect(Attachments.appending(["/a", "/b"], to: "") == "@/a @/b ")
        #expect(Attachments.appending([], to: "x") == "x")
    }

    @Test func toolInputsReadNestedValues() {
        let input = ToolInput(#"{"a":"x","list":[{"b":"y"},3],"flag":true}"#)
        #expect(input.string("a") == "x")
        #expect(input.string("flag") == nil)
        #expect(input.objects("list").compactMap { $0.string("b") } == ["y"])
    }
}

@MainActor
@Suite struct ComposerOutboxTests {
    @Test func theQueueIsSentInOrderOnceTheTurnEnds() async {
        let outbox = ComposerOutbox()
        let commands = RecordingCommands()
        outbox.enqueue("un", in: "s")
        outbox.enqueue("deux", in: "s")
        await outbox.sessionChanged("s", to: .working, through: commands) { .working }
        #expect(commands.commands.isEmpty)
        await outbox.sessionChanged("s", to: .waiting, through: commands) { .waiting }
        #expect(commands.commands == [.send("un", now: false), .send("deux", now: false)])
        #expect(outbox.messages(in: "s").isEmpty)
    }

    @Test func aMessageSentNowLeavesTheQueue() async {
        let outbox = ComposerOutbox()
        let commands = RecordingCommands()
        outbox.enqueue("un", in: "s")
        outbox.enqueue("deux", in: "s")
        let second = outbox.messages(in: "s")[1]
        await outbox.sendNow(second.id, in: "s", through: commands)
        #expect(commands.commands == [.send("deux", now: true)])
        #expect(outbox.messages(in: "s").map(\.text) == ["un"])
    }

    @Test func aCancelledMessageIsNeverSent() async {
        let outbox = ComposerOutbox()
        let commands = RecordingCommands()
        outbox.enqueue("un", in: "s")
        outbox.cancel(outbox.messages(in: "s")[0].id, in: "s")
        await outbox.flush("s", through: commands) { .waiting }
        #expect(commands.commands.isEmpty)
    }

    @Test func aRefusedMessageStopsTheFlushAndKeepsTheRestInOrder() async {
        let outbox = ComposerOutbox()
        let commands = RecordingCommands()
        commands.refused = ["deux"]
        for text in ["un", "deux", "trois"] { outbox.enqueue(text, in: "s") }
        await outbox.flush("s", through: commands) { .waiting }
        #expect(commands.commands == [.send("un", now: false)])
        #expect(outbox.messages(in: "s").map(\.text) == ["deux", "trois"])
    }

    @Test func aRefusedFlushIsTriedAgainUntilTheQueueIsEmpty() async {
        let outbox = ComposerOutbox { _ in await Task.yield() }
        let commands = RecordingCommands()
        commands.refusals = ["un": 2]
        outbox.enqueue("un", in: "s")
        outbox.enqueue("deux", in: "s")
        await outbox.flush("s", through: commands) { .waiting }
        for _ in 0..<1_000 where outbox.isRetrying("s") { await Task.yield() }
        #expect(!outbox.isRetrying("s"))
        #expect(commands.commands == [.send("un", now: false), .send("deux", now: false)])
        #expect(outbox.messages(in: "s").isEmpty)
    }

    @Test func aMessageRefusedForGoodIsMarkedAndTheOthersGoOut() async {
        let outbox = ComposerOutbox { _ in await Task.yield() }
        let commands = RecordingCommands()
        commands.rejected = ["un"]
        outbox.enqueue("un", in: "s")
        outbox.enqueue("deux", in: "s")
        await outbox.flush("s", through: commands) { .waiting }
        #expect(!outbox.isRetrying("s"))
        #expect(commands.commands == [.send("deux", now: false)])
        #expect(outbox.messages(in: "s").map(\.text) == ["un"])
        #expect(outbox.messages(in: "s").map(\.isRefused) == [true])
        #expect(!outbox.hasSendable(in: "s"))
        outbox.enqueue("trois", in: "s")
        await outbox.flush("s", through: commands) { .waiting }
        #expect(commands.commands.last == .send("trois", now: false))
        #expect(outbox.messages(in: "s").map(\.text) == ["un"])
    }

    @Test func aMessageRefusedForGoodWhenSentNowIsMarked() async {
        let outbox = ComposerOutbox()
        let commands = RecordingCommands()
        commands.rejected = ["un"]
        outbox.enqueue("un", in: "s")
        await outbox.sendNow(outbox.messages(in: "s")[0].id, in: "s", through: commands)
        #expect(outbox.messages(in: "s").map(\.isRefused) == [true])
    }

    @Test func theRetriesEndWithTheSessionAndItsMessages() async {
        let outbox = ComposerOutbox { _ in await Task.yield() }
        let commands = RecordingCommands()
        commands.refused = ["un"]
        outbox.enqueue("un", in: "s")
        await outbox.flush("s", through: commands) { nil }
        for _ in 0..<1_000 where outbox.isRetrying("s") { await Task.yield() }
        #expect(!outbox.isRetrying("s"))
        #expect(outbox.messages(in: "s").isEmpty)
    }

    @Test func aRetryWaitsForTheSessionToBeIdle() async {
        let outbox = ComposerOutbox { _ in await Task.yield() }
        let commands = RecordingCommands()
        commands.refusals = ["un": 1]
        let state = StateBox(.working)
        outbox.enqueue("un", in: "s")
        await outbox.flush("s", through: commands) { state.value }
        for _ in 0..<50 { await Task.yield() }
        #expect(commands.commands.isEmpty)
        state.value = .waiting
        for _ in 0..<1_000 where outbox.isRetrying("s") { await Task.yield() }
        #expect(commands.commands == [.send("un", now: false)])
    }

    @Test func onlyErrorsThatStayEndTheRetries() {
        #expect(ComposerOutbox.isPermanent(StoreError.unknownSession("s")))
        #expect(ComposerOutbox.isPermanent(HTTPError.unexpectedStatus(404)))
        #expect(!ComposerOutbox.isPermanent(HTTPError.unexpectedStatus(429)))
        #expect(!ComposerOutbox.isPermanent(HTTPError.unexpectedStatus(503)))
        #expect(!ComposerOutbox.isPermanent(StoreError.unknownMachine("m")))
        #expect(!ComposerOutbox.isPermanent(RecordingCommands.Failure()))
    }

    @Test func aMessageRefusedNowGoesBackToTheFront() async {
        let outbox = ComposerOutbox()
        let commands = RecordingCommands()
        commands.refused = ["deux"]
        outbox.enqueue("un", in: "s")
        outbox.enqueue("deux", in: "s")
        await outbox.sendNow(outbox.messages(in: "s")[1].id, in: "s", through: commands)
        #expect(outbox.messages(in: "s").map(\.text) == ["deux", "un"])
    }
}
