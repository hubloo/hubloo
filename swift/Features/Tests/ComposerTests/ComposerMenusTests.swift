import Composer
import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

/// The menus of the composer as the machine of the session lists them: the models, the slash
/// commands and skills, the files of its folder.
@MainActor
@Suite struct ComposerMenusTests {
    private func command(
        _ name: String, kind: Hubloo_V1_CommandKind = .command, aliases: [String] = [], description: String = ""
    ) -> Hubloo_V1_Command {
        .with {
            $0.name = name
            $0.kind = kind
            $0.aliases = aliases
            $0.description_p = description
        }
    }

    /// A composer of session ses_1 on a machine that answers through transport.
    private func connected(_ transport: FakeTransport) async -> ComposerModel {
        let store = await Store.connected(
            machine: PreviewFixtures.machineID, transport: transport, sessions: [Sessions.session()])
        return ComposerModel(
            sessionID: Sessions.id, store: store, outbox: ComposerOutbox(), commands: RecordingCommands())
    }

    @Test func aSlashListsTheCommandsOfTheAgent() async {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions/ses_1/commands",
            answer: Hubloo_V1_ListCommandsResponse.with {
                $0.commands = [
                    command("compact", description: "Résumer la conversation"),
                    command("pr-workflow", kind: .skill),
                ]
            })
        let model = await connected(transport)

        model.text = "/"
        await model.refreshSuggestions()
        #expect(model.suggestions.map(\.name) == ["/compact", "/pr-workflow"])
        #expect(model.suggestions.map(\.detail) == ["Résumer la conversation", "Skill"])
        #expect(model.suggestions.map(\.symbol) == [.terminal, .book])

        model.text = "/pr"
        await model.refreshSuggestions()
        #expect(model.suggestions.map(\.name) == ["/pr-workflow"])
        #expect(
            transport.requests.filter { $0.path.hasSuffix("/commands") }.count == 1,
            "the commands are asked once, then filtered")
    }

    @Test func anAtSearchesTheFilesOfTheFolder() async {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions/ses_1/files",
            answer: Hubloo_V1_SuggestFilesResponse.with {
                $0.files = [.with { $0.path = "src/routes/users.ts" }]
            })
        let model = await connected(transport)

        model.text = "lis @us"
        await model.refreshSuggestions()

        #expect(model.suggestions.map(\.name) == ["@users.ts"])
        #expect(transport.requests.last?.path == "/v1/sessions/ses_1/files?query=us&limit=8")
        if let first = model.suggestions.first { model.accept(first) }
        #expect(model.text == "lis @src/routes/users.ts ")
    }

    @Test func aMachineThatCannotAnswerLeavesWhatTheSessionUsed() async {
        let model = await connected(FakeTransport())
        model.text = "/"
        await model.refreshSuggestions()
        #expect(model.suggestions.isEmpty)
    }

    @Test func aFolderKeepsTheListOpenOnWhatItHolds() async {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions/ses_1/files",
            answer: Hubloo_V1_SuggestFilesResponse.with {
                $0.files = [
                    .with {
                        $0.path = "src"
                        $0.directory = true
                    }
                ]
            })
        let model = await connected(transport)

        model.text = "@sr"
        await model.refreshSuggestions()
        #expect(model.suggestions.map(\.name) == ["@src/"])
        if let first = model.suggestions.first { model.accept(first) }

        #expect(model.text == "@src/")
        await model.refreshSuggestions()
        #expect(transport.requests.last?.path == "/v1/sessions/ses_1/files?query=src/&limit=8")
    }

    @Test func theModelMenuIsTheOneOfTheMachine() async {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions/ses_1/models",
            answer: Hubloo_V1_ListModelsResponse.with {
                $0.models = [
                    .with {
                        $0.id = "opus"
                        $0.resolvedID = "claude-opus-5-5"
                        $0.family = "opus"
                        $0.provider = "anthropic"
                        $0.order = 0
                        $0.effortLevels = ["low", "high"]
                    },
                    .with {
                        $0.id = "haiku"
                        $0.family = "haiku"
                        $0.version = "5.5"
                        $0.order = 1
                    },
                ]
            })
        let model = await connected(transport)
        #expect(model.models.isEmpty, "the models are asked when the menu opens")

        await model.loadModels()

        let options = SessionSettingsMenus.modelOptions(model.models, current: model.model)
        #expect(
            options.dropFirst().map(\.id) == ["claude-opus-5-5", "haiku"], "the session runs what the alias stands for")
        #expect(options.dropFirst().map(\.title) == ["Opus", "Haiku 5.5"])
        #expect(model.efforts == ["low", "high"])
    }

    /// A store of session ses_1 on a machine that answers through transport.
    private func store(_ transport: FakeTransport) async -> Store {
        await Store.connected(machine: PreviewFixtures.machineID, transport: transport, sessions: [Sessions.session()])
    }

    private func composer(of store: Store) -> ComposerModel {
        ComposerModel(sessionID: Sessions.id, store: store, outbox: ComposerOutbox(), commands: RecordingCommands())
    }

    private func answerCommands(_ names: [String], on transport: FakeTransport) {
        transport.on(
            "GET", "/v1/sessions/ses_1/commands",
            answer: Hubloo_V1_ListCommandsResponse.with { $0.commands = names.map { command($0) } })
    }

    @Test func aComposerOpenedAgainShowsTheMenusKnownWithoutAsking() async {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions/ses_1/models",
            answer: Hubloo_V1_ListModelsResponse.with { $0.models = [.with { $0.id = "opus" }] })
        answerCommands(["review"], on: transport)
        let store = await store(transport)
        let first = composer(of: store)
        await first.loadModels()
        first.text = "/"
        await first.refreshSuggestions()
        let asked = transport.requests.count

        let again = composer(of: store)
        #expect(again.models.map(\.id) == ["opus"], "the models show before the menu opens")
        await again.loadModels()
        again.text = "/"
        await again.refreshSuggestions()

        #expect(again.suggestions.map(\.name) == ["/review"])
        #expect(transport.requests.count == asked, "switching back to a session asks its machine nothing")
    }

    @Test func anOpenListTakesTheFreshCommandsOnceTheyCome() async {
        let transport = FakeTransport()
        answerCommands(["review"], on: transport)
        let store = await store(transport)
        var now = Date(timeIntervalSince1970: 1_000)
        store.menuClock = { now }
        let model = composer(of: store)
        model.text = "/"
        await model.refreshSuggestions()
        #expect(model.suggestions.map(\.name) == ["/review"])

        answerCommands(["review", "pdf"], on: transport)
        now += Store.menuRefreshInterval
        model.text = "/p"
        await model.refreshSuggestions()

        #expect(model.suggestions.map(\.name) == ["/pdf"])
        #expect(transport.requests.filter { $0.path.hasSuffix("/commands") }.count == 2)
    }

    @Test func theCommandsKeptStayWhenTheMachineCannotAnswer() async {
        let transport = FakeTransport()
        answerCommands(["review"], on: transport)
        let store = await store(transport)
        var now = Date(timeIntervalSince1970: 1_000)
        store.menuClock = { now }
        let model = composer(of: store)
        model.text = "/"
        await model.refreshSuggestions()

        transport.on("GET", "/v1/sessions/ses_1/commands") { _ in throw URLError(.cannotConnectToHost) }
        now += Store.menuRefreshInterval
        model.text = "/r"
        await model.refreshSuggestions()

        #expect(model.suggestions.map(\.name) == ["/review"])
    }

    @Test func aMachineThatIsDownIsAskedOnceWhileTheUserTypes() async {
        let transport = FakeTransport()
        let store = await store(transport)
        var now = Date(timeIntervalSince1970: 1_000)
        store.menuClock = { now }
        let model = composer(of: store)
        let asked = { transport.requests.filter { $0.path.hasSuffix("/commands") }.count }

        for typed in ["/", "/r", "/re"] {
            model.text = typed
            await model.refreshSuggestions()
        }
        #expect(asked() == 1)

        answerCommands(["review"], on: transport)
        now += Store.menuRetryDelay
        model.text = "/rev"
        await model.refreshSuggestions()
        #expect(model.suggestions.map(\.name) == ["/review"])
        #expect(asked() == 2)
    }

    @Test func commandsThatStartWithWhatWasTypedComeFirst() {
        let commands = [command("code-review"), command("review"), command("rv", aliases: ["revue"])]
        #expect(
            SessionSuggestions.suggestions(for: "rev", commands: commands).map(\.name) == [
                "/review", "/rv", "/code-review",
            ])
        let many = (1...20).map { command("c\($0)") }
        #expect(SessionSuggestions.suggestions(for: "", commands: many).count == SessionSuggestions.limit)
    }

    @Test func aFileReadsAsItsNameInItsFolder() {
        let nested = SessionSuggestions.suggestion(for: .with { $0.path = "src/routes/users.ts" })
        #expect(nested.id == "src/routes/users.ts")
        #expect(nested.detail == "src/routes")
        let top = SessionSuggestions.suggestion(for: .with { $0.path = "Makefile" })
        #expect(top.name == "@Makefile")
        #expect(top.detail == nil)
        let folder = SessionSuggestions.suggestion(
            for: .with {
                $0.path = "src/"
                $0.directory = true
            })
        #expect(folder.id == "src/")
        #expect(folder.symbol == .folder)
    }

    @Test func theModelsOfTheServiceKeepItsOrderAndItsNames() {
        let alias = ModelNaming.choice(
            for: .with {
                $0.id = "best"
                $0.displayName = "Meilleur (recommandé)"
                $0.order = 1
            })
        #expect(alias.title == "Meilleur (recommandé)")
        let bedrock = ModelNaming.choice(
            for: .with {
                $0.id = "anthropic.claude-sonnet"
                $0.family = "sonnet"
                $0.version = "5"
                $0.provider = "bedrock"
                $0.order = 0
            })
        #expect(bedrock.title == "Sonnet 5")
        #expect(bedrock.provider == "Amazon Bedrock")
        #expect(ModelNaming.ordered([alias, bedrock]).map(\.id) == ["anthropic.claude-sonnet", "best"])
    }

    @Test func theEffortMenuOffersWhatTheModelTakes() {
        #expect(
            SessionSettingsMenus.effortOptions(current: "high", levels: ["low", "medium"]).map(\.id) == [
                "", "low", "medium", "high",
            ])
        #expect(SessionSettingsMenus.effortOptions(current: "low", levels: nil).count == Kit.Effort.allCases.count + 1)
        #expect(SessionSettingsMenus.effortOptions(current: "low", levels: []).count == Kit.Effort.allCases.count + 1)
    }
}
