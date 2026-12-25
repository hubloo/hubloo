import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import SwiftProtobuf
import Testing

@testable import Composer
@testable import Kit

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
        #expect(prompt.question == "Run this command?")
        #expect(prompt.subject == "npm test")
        #expect(prompt.isCode)
    }

    @Test func aPlanIsSummedUpByItsTitleAndItsSteps() {
        let prompt = prompt("ExitPlanMode", #"{"plan":"Rate limit sur /login\n1. a\n2. b\n3. c\n4. d"}"#)
        #expect(prompt.kind == .plan)
        #expect(prompt.subject == "Rate limit sur /login · 4 steps")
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
        #expect(PermissionPrompt(request).subject == "Cache · 2 steps")
    }

    @Test func anMCPToolIsNamedWithItsServer() {
        #expect(prompt("mcp__github__create_pull_request", "{}").question == "Use github · create_pull_request?")
    }

    private func folders(_ input: String, of taskID: String = "tsk_page") -> PermissionPrompt {
        var request = Hubloo_V1_PermissionRequest()
        request.toolName = "mcp__hubloo__add_folders"
        request.inputJson = input
        return PermissionPrompt(request, of: taskID) { ["tsk_page": "Migration", "tsk_other": "Refonte"][$0] }
    }

    @Test func foldersToAddAreAllNamedUnderTheFolderThatHoldsThem() {
        let home = NSHomeDirectory()
        let prompt = folders(
            #"{"folders":["\#(home)/dev/api","/srv/api/","\#(home)/dev/app","/srv/api","/srv/web"]}"#)

        #expect(prompt.kind == .tool, "allowed, always allowed or refused as any tool")
        #expect(prompt.question == "Add 4 folders to the task?")
        #expect(
            prompt.folders == [
                DockGroup("~/dev", items: ["api", "app"]), DockGroup("/srv", items: ["api", "web"]),
            ], "two clones of one name each under their own folder, one named twice said once")
        #expect(prompt.subject == nil)
    }

    @Test func oneFolderAloneIsNamedToo() {
        let prompt = folders(#"{"folders":["/srv/old/api"]}"#)
        #expect(prompt.folders == [DockGroup("/srv/old", items: ["api"])])
    }

    @Test func foldersForAnotherTaskThanThatOfTheChatNameIt() {
        let paths = #""folders":["/srv/api","/srv/web"]"#
        #expect(folders("{\(paths)}").question == "Add 2 folders to the task?")
        #expect(folders(#"{"task_id":"",\#(paths)}"#).question == "Add 2 folders to the task?")
        #expect(folders(#"{"task_id":"tsk_page",\#(paths)}"#).question == "Add 2 folders to the task?")
        #expect(folders(#"{"task_id":"tsk_other",\#(paths)}"#).question == "Add 2 folders to “Refonte”?")
        #expect(
            folders(#"{"task_id":"tsk_gone",\#(paths)}"#).question == "Add 2 folders to “tsk_gone”?",
            "one the app does not know is never taken for that of the page")
    }

    @MainActor @Test func theComposerNamesTheOtherTaskAsTheAppHoldsIt() async {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = [.with { $0.id = "spc_1" }] })
        let tasks = ["tsk_page": "Migration", "tsk_other": "Refonte"].map { id, title in
            Hubloo_V1_Task.with { ($0.id, $0.title, $0.spaceID) = (id, title, "spc_1") }
        }
        transport.on("GET", "/v1/spaces/spc_1/tasks", answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = tasks })
        var session = PreviewFixtures.session("small", "Small", cwd: "/work", state: .waiting)
        (session.machineID, session.taskID, session.taskRole) = ("m", "tsk_page", .panel)
        session.pendingPermissions = ["tsk_other", "tsk_page"].map { taskID in
            .with {
                $0.requestID = taskID
                $0.toolName = "mcp__hubloo__add_folders"
                $0.inputJson = #"{"task_id":"\#(taskID)","folders":["/srv/api","/srv/web"]}"#
            }
        }
        let store = await Store.connected(machine: "m", transport: transport, sessions: [session])
        store.followTasks(of: "m")
        await eventually("the tasks") { store.tasks.tree(of: "spc_1") != nil }

        let model = ComposerModel(sessionID: "small", store: store)
        #expect(model.prompt?.question == "Add 2 folders to “Refonte”?")
        session.pendingPermissions.removeFirst()
        store.apply(.event(.with { $0.session = session }), from: "m")
        #expect(model.prompt?.question == "Add 2 folders to the task?")
        await store.disconnect(machine: "m")
    }

    @Test(arguments: ["{}", "not json", #"{"folders":[]}"#, #"{"folders":"/srv/api"}"#, #"{"folders":["/srv/api",3]}"#])
    func foldersThatCannotBeReadAskForTheToolAlone(input: String) {
        let prompt = folders(input)
        #expect(prompt.question == "Use hubloo · add_folders?")
        #expect(prompt.folders.isEmpty, "never a part of the list for the whole")
    }

    @Test func aMalformedInputAsksWithoutSubject() {
        #expect(prompt("Bash", "not json").subject == nil)
    }

    @Test func eachToolOfFilesAndOfTheWebAsksWithItsSubject() {
        let write = prompt("Write", #"{"path":"/repo/new.ts"}"#)
        #expect(write.question == "Create this file?")
        #expect(write.subject == "/repo/new.ts")
        let edit = prompt("NotebookEdit", #"{"notebook_path":"/repo/a.ipynb"}"#)
        #expect(edit.question == "Edit this file?")
        #expect(edit.subject == "/repo/a.ipynb")
        #expect(prompt("MultiEdit", #"{"file_path":"/repo/b.ts"}"#).subject == "/repo/b.ts")
        let fetch = prompt("WebFetch", #"{"url":"https://example.com"}"#)
        #expect(fetch.question == "Open this page?")
        #expect(fetch.isCode)
        let search = prompt("WebSearch", #"{"query":"swift testing"}"#)
        #expect(search.question == "Search the web?")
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
        #expect(ModelNaming.choice(for: "claude-opus-5-5").name == "Opus 5.5")
        #expect(ModelNaming.choice(for: "claude-sonnet-4-5-20250929").name == "Sonnet 4.5")
        #expect(ModelNaming.choice(for: "claude-opus-5-5[1m]").name == "Opus 5.5", "the window aside")
        #expect(ModelNaming.choice(for: "gpt").name == "Gpt")
        #expect(ModelNaming.choice(for: "gpt").provider == "Other")
    }

    @Test func theMenuGoesFromTheMostCapableFamilyAndTheNewestVersion() {
        let ids = [
            "claude-sonnet-5", "claude-opus-5", "local-1", "claude-opus-5-5", "claude-fable-5", "claude-opus-5-10",
        ]
        let selection = ModelSelection(
            setting: ModelSetting(model: "claude-opus-5"), models: ModelNaming.choices(ids: ids + [""]), defaults: nil)
        let models = selection.content.models
        #expect(models.map(\.title) == ["Fable 5", "Opus 5.10", "Opus 5.5", "Opus 5", "Sonnet 5", "Local 1"])
        #expect(models.map(\.section) == ["Anthropic", "Anthropic", "Anthropic", "Anthropic", "Anthropic", "Other"])
        #expect(
            models.map(\.group) == [nil, "Opus", "Opus", "Opus", nil, nil], "a family of one model needs no heading")
        #expect(selection.content.model == "claude-opus-5")
    }

    @Test func theCurrentModelIsAlwaysInTheMenu() {
        let selection = ModelSelection(setting: ModelSetting(model: "claude-haiku-5-5"), models: [], defaults: nil)
        #expect(selection.content.models.map(\.title) == ["Haiku 5.5"])
        #expect(selection.content.model == "claude-haiku-5-5")
    }

    @Test func aModeLeftEmptyIsTheOneTheAgentStartsIn() {
        #expect(SessionSettingsMenus.mode("") == .default, "the agent starts in Ask when given no mode")
    }

    @Test func shiftTabGoesRoundWithoutBypass() {
        #expect(SessionSettingsMenus.mode(after: .auto) == .plan)
        #expect(SessionSettingsMenus.mode(after: .default) == .auto)
        #expect(SessionSettingsMenus.mode(after: .bypassPermissions) == .auto)
        #expect(
            SessionSettingsMenus.modeOptions.map(\.title) == [
                "Auto", "Plan", "Accept Edits", "Ask", "Bypass Permissions",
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

    @Test func aCompactionReadsWithItsOwnTimeAndWhatAStopCosts() throws {
        let turnStart = Date(timeIntervalSince1970: 1_000)
        let compactionStart = Date(timeIntervalSince1970: 1_300)
        var activity = Hubloo_V1_Activity()
        activity.phase = .sending
        activity.inputTokens = 41
        activity.since = Google_Protobuf_Timestamp(date: turnStart)
        activity.compactingSince = Google_Protobuf_Timestamp(date: compactionStart)
        let reading = try #require(ActivityReading(activity))
        #expect(reading.phase == .compacting)
        #expect(reading.since == compactionStart)
        #expect(reading.tick == compactionStart)
        #expect(reading.detail == .text("stopping cancels it"))
        #expect(!reading.isStalled, "it says nothing for minutes, and moves all the same")

        activity.clearCompactingSince()
        #expect(ActivityReading(activity)?.phase == .sending)
        #expect(ActivityReading(activity)?.since == turnStart)
    }

    @Test func aRetryOfTheAPIDuringACompactionReadsAsTheRetry() {
        var activity = Hubloo_V1_Activity()
        activity.phase = .sending
        activity.compactingSince = Google_Protobuf_Timestamp(date: .now)
        activity.retry.attempt = 2
        activity.retry.maxRetries = 10
        #expect(ActivityReading(activity)?.phase == .waiting)
        #expect(ActivityReading(activity)?.isStalled == true)
    }

    @Test func anIdleAgentShowsNoCompaction() {
        var activity = Hubloo_V1_Activity()
        activity.phase = .idle
        activity.compactingSince = Google_Protobuf_Timestamp(date: .now)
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
