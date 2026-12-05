import Foundation
import Testing

@testable import Kit

extension StoreTests {
    @Test func listsTheModelsOfASessionOnItsMachine() async throws {
        let store = await storeWithSession()
        http.on(
            "GET", "/v1/sessions/ses_1/models",
            answer: Hubloo_V1_ListModelsResponse.with {
                $0.models = [.with { $0.id = "opus" }, .with { $0.id = "sonnet" }]
            })

        #expect(try await store.models(for: "ses_1").map(\.id) == ["opus", "sonnet"])
        await #expect(throws: StoreError.unknownSession("ses_9")) { try await store.models(for: "ses_9") }
        await store.disconnect(machine: "m1")
    }

    @Test func listsTheCommandsOfASession() async throws {
        let store = await storeWithSession()
        http.on(
            "GET", "/v1/sessions/ses_1/commands",
            answer: Hubloo_V1_ListCommandsResponse.with {
                $0.commands = [.with { $0.name = "review" }]
            })

        #expect(try await store.commands(for: "ses_1").map(\.name) == ["review"])
        await store.disconnect(machine: "m1")
    }

    @Test func suggestsFilesForAnEscapedQuery() async throws {
        let store = await storeWithSession()
        http.on(
            "GET", "/v1/sessions/ses_1/files",
            answer: Hubloo_V1_SuggestFilesResponse.with {
                $0.files = [.with { $0.path = "src/a&b.ts" }]
            })

        let files = try await store.suggestFiles(for: "ses_1", query: "a&b", limit: 8)

        #expect(files.map(\.path) == ["src/a&b.ts"])
        #expect(http.requests.last?.path == "/v1/sessions/ses_1/files?query=a%26b&limit=8")
        await store.disconnect(machine: "m1")
    }

    @Test func suggestsTheFirstFilesWithoutAQuery() async throws {
        let store = await storeWithSession()
        http.on("GET", "/v1/sessions/ses_1/files", answer: Hubloo_V1_SuggestFilesResponse())

        _ = try await store.suggestFiles(for: "ses_1", query: "", limit: 0)

        #expect(http.requests.last?.path == "/v1/sessions/ses_1/files")
        await store.disconnect(machine: "m1")
    }

    /// Answers the commands of ses_1 with names, counting the requests.
    private func answerCommands(_ names: [String]) {
        http.on(
            "GET", "/v1/sessions/ses_1/commands",
            answer: Hubloo_V1_ListCommandsResponse.with {
                $0.commands = names.map { name in .with { $0.name = name } }
            })
    }

    private var commandRequests: Int { http.requests.filter { $0.path.hasSuffix("/commands") }.count }

    @Test func keepsTheMenusAndAsksAgainOnlyOnceTheyAreOld() async throws {
        let store = await storeWithSession()
        var now = Date(timeIntervalSince1970: 1_000)
        store.menuClock = { now }
        #expect(store.keptCommands(for: "ses_1") == nil)
        answerCommands(["review"])

        #expect(await store.refreshCommands(for: "ses_1")?.map(\.name) == ["review"])
        answerCommands(["pdf"])
        now += Store.menuRefreshInterval - 1
        #expect(await store.refreshCommands(for: "ses_1")?.map(\.name) == ["review"])
        #expect(commandRequests == 1, "a session switched back to within the interval asks nothing")

        now += 1
        #expect(
            store.keptCommands(for: "ses_1")?.map(\.name) == ["review"], "the old menu shows until the new one comes")
        #expect(await store.refreshCommands(for: "ses_1")?.map(\.name) == ["pdf"])
        #expect(commandRequests == 2)
        await store.disconnect(machine: "m1")
    }

    @Test func aFailedLoadKeepsTheMenuKeptAndWaitsBeforeAskingAgain() async throws {
        let store = await storeWithSession()
        var now = Date(timeIntervalSince1970: 1_000)
        store.menuClock = { now }
        answerCommands(["review"])
        await store.refreshCommands(for: "ses_1")
        http.on("GET", "/v1/sessions/ses_1/commands") { _ in throw URLError(.cannotConnectToHost) }
        now += Store.menuRefreshInterval

        #expect(await store.refreshCommands(for: "ses_1")?.map(\.name) == ["review"])
        await store.refreshCommands(for: "ses_1")
        #expect(commandRequests == 2, "a machine that is down is not asked again at each keystroke")

        answerCommands(["pdf"])
        now += Store.menuRetryDelay
        #expect(await store.refreshCommands(for: "ses_1")?.map(\.name) == ["pdf"])
        #expect(commandRequests == 3)
        await store.disconnect(machine: "m1")
    }

    @Test func theRequestsDuringALoadShareIt() async throws {
        let store = await storeWithSession()
        http.on(
            "GET", "/v1/sessions/ses_1/models",
            answer: Hubloo_V1_ListModelsResponse.with { $0.models = [.with { $0.id = "opus" }] })

        async let first = store.refreshModels(for: "ses_1")
        async let second = store.refreshModels(for: "ses_1")
        let both = await [first, second]

        #expect(both.map { $0?.map(\.id) } == [["opus"], ["opus"]])
        #expect(http.requests.filter { $0.path.hasSuffix("/models") }.count == 1)
        await store.disconnect(machine: "m1")
    }

    @Test func aSessionShowsTheMenusOfItsFolderUntilItsOwnFail() async throws {
        let store = await storeWithSession()
        store.apply(sessionEvent(2, session("ses_2")), from: "m1")
        answerCommands(["review"])
        await store.refreshCommands(for: "ses_1")

        #expect(store.keptCommands(for: "ses_2")?.map(\.name) == ["review"])
        #expect(store.keptCommands(for: "ses_9") == nil)
        await store.refreshCommands(for: "ses_2")
        #expect(store.keptCommands(for: "ses_2") == nil, "the menu of the folder no longer stands for its own")
        #expect(store.keptCommands(for: "ses_1")?.map(\.name) == ["review"])
        await store.disconnect(machine: "m1")
    }

    @Test func aSessionInANewFolderShowsTheCommandsOfItsMachineUntilItsOwnFail() async throws {
        let store = await storeWithSession()
        var elsewhere = session("ses_2")
        elsewhere.cwd = "/elsewhere"
        store.apply(sessionEvent(2, elsewhere), from: "m1")
        store.apply(sessionEvent(3, session("ses_3")), from: "m2")
        answerCommands(["review"])
        await store.refreshCommands(for: "ses_1")

        #expect(store.keptCommands(for: "ses_2") == nil, "another folder may hold other commands")
        #expect(store.keptMachineCommands(for: "ses_2")?.map(\.name) == ["review"])
        #expect(store.keptMachineCommands(for: "ses_3") == nil, "another machine offers other commands")
        await store.refreshCommands(for: "ses_2")
        #expect(store.keptMachineCommands(for: "ses_2") == nil, "nor once its own cannot be listed")
        await store.disconnect(machine: "m1")
    }

    @Test func onlyTheSessionsOfTheSameWorktreeAndSettingsShareTheMenusOfAFolder() async throws {
        let store = await storeWithSession()
        var otherSettings = session("ses_2")
        otherSettings.settings.env = ["ANTHROPIC_BASE_URL": "https://gateway.example"]
        store.apply(sessionEvent(2, otherSettings), from: "m1")
        var sameSettings = session("ses_3")
        sameSettings.settings.model = "opus"
        store.apply(sessionEvent(3, sameSettings), from: "m1")
        store.apply(sessionEvent(4, session("ses_4")), from: "m1")
        store.apply(
            .event(
                .with {
                    $0.seq = 5
                    $0.git = .with {
                        $0.sessionID = "ses_4"
                        $0.worktree = "fix-login"
                    }
                }), from: "m1")
        answerCommands(["review"])
        await store.refreshCommands(for: "ses_1")

        #expect(store.keptCommands(for: "ses_2") == nil, "other settings may offer other commands")
        #expect(store.keptCommands(for: "ses_3")?.map(\.name) == ["review"], "the model changes no menu")
        #expect(store.keptCommands(for: "ses_4") == nil, "another worktree may hold other commands")
        await store.disconnect(machine: "m1")
    }

    @Test func theMenusGoWithTheirSessionAndTheirMachine() async throws {
        let store = await storeWithSession()
        store.apply(sessionEvent(2, session("ses_2")), from: "m1")
        answerCommands(["review"])
        await store.refreshCommands(for: "ses_1")

        store.apply(
            sessionEvent(
                3,
                .with {
                    $0.id = "ses_1"
                    $0.deleted = true
                }), from: "m1")
        #expect(store.menus.commands[ComposerMenus.sessionKey("ses_1")] == nil)
        #expect(store.keptCommands(for: "ses_2")?.map(\.name) == ["review"], "the folder keeps its menu")

        await store.forgetMachines(except: [])
        #expect(store.menus.commands.isEmpty)
    }

    @Test func keepsTheModelAndTheEffortASessionThatNamesNoneRunsWith() async throws {
        let store = await storeWithSession()
        store.apply(sessionEvent(2, session("ses_2")), from: "m1")
        #expect(store.keptModelDefaults(for: "ses_1") == nil)
        http.on(
            "GET", "/v1/sessions/ses_1/models",
            answer: Hubloo_V1_ListModelsResponse.with {
                $0.models = [.with { $0.id = "opus" }]
                $0.defaultModel = "claude-opus-5-5"
                $0.defaultEffort = "medium"
            })

        await store.refreshModels(for: "ses_1")

        let defaults = ModelDefaults(model: "claude-opus-5-5", effort: "medium")
        #expect(store.keptModelDefaults(for: "ses_1") == defaults)
        #expect(store.keptModelDefaults(for: "ses_2") == defaults, "another session of the machine knows them")
        #expect(store.keptModelDefaults(onMachine: "m1") == defaults)
        #expect(store.keptModelDefaults(onMachine: nil) == defaults)
        #expect(store.keptModelDefaults(onMachine: "m2") == nil)
        await store.disconnect(machine: "m1")
    }

    @Test func aForcedRefreshAsksTheModelsAgainWhateverTheirAge() async throws {
        let store = await storeWithSession()
        store.menuClock = { Date(timeIntervalSince1970: 1_000) }
        let answer = { (effort: String) in
            self.http.on(
                "GET", "/v1/sessions/ses_1/models",
                answer: Hubloo_V1_ListModelsResponse.with {
                    $0.models = [.with { $0.id = "opus" }]
                    $0.runningEffort = effort
                })
        }
        answer("xhigh")
        await store.refreshModels(for: "ses_1")
        answer("medium")

        await store.refreshModels(for: "ses_1")
        #expect(store.keptRunningEffort(for: "ses_1") == "xhigh", "fresh: not asked again")
        await store.refreshModels(for: "ses_1", force: true)

        #expect(store.keptRunningEffort(for: "ses_1") == "medium", "the effort of the model the agent switched to")
        #expect(http.requests.filter { $0.path.hasSuffix("/models") }.count == 2)
        await store.disconnect(machine: "m1")
    }

    @Test func keepsTheContextWindowTheLastTurnOfTheAgentReported() async throws {
        let store = await storeWithSession()
        func ended(_ position: Int64, window: Int64, agent: String = "") -> Hubloo_V1_Item {
            var ended = item("itm_\(position)", at: position)
            ended.agentID = agent
            ended.turnEnded = .with { $0.contextWindow = window }
            return ended
        }
        #expect(store.contextWindow(of: "ses_1") == nil, "no turn ended yet")

        store.apply(itemEvent(2, ended(5, window: 200_000)), from: "m1")
        store.apply(itemEvent(3, ended(9, window: 1_000_000)), from: "m1")
        store.apply(itemEvent(4, ended(7, window: 200_000)), from: "m1")
        store.apply(itemEvent(5, ended(12, window: 400_000, agent: "toolu_01Sub")), from: "m1")
        store.apply(itemEvent(6, ended(13, window: 0)), from: "m1")

        #expect(store.contextWindow(of: "ses_1") == 1_000_000, "the last turn of the session's own agent")
        await store.disconnect(machine: "m1")
    }

    @Test func aCachedContextWindowGoesWhenTheModelChangedWhileTheAppWasClosed() {
        var cached = session("ses_1")
        cached.settings.model = "opus"
        var ended = item("itm_5", at: 5)
        ended.turnEnded = .with { $0.contextWindow = 1_000_000 }
        let store = makeStore(
            snapshot: StoreSnapshot(machines: ["m1": .init(sessions: [cached], items: ["ses_1": [ended]])]))
        #expect(store.contextWindow(of: "ses_1") == 1_000_000, "the window of the last turn the cache holds")

        var changed = cached
        changed.settings.model = "haiku"
        store.apply(.reload(sessions: [changed], cursor: 5), from: "m1")

        #expect(store.contextWindow(of: "ses_1") == nil, "the service tells the model changed since")
    }

    @Test func forgetsTheContextWindowWhenTheModelChangesOrTheAgentStartsAgain() async throws {
        let store = await storeWithSession()
        func ended(_ position: Int64) -> Hubloo_V1_Item {
            var ended = item("itm_\(position)", at: position)
            ended.turnEnded = .with { $0.contextWindow = 1_000_000 }
            return ended
        }
        var current = try #require(store.session("ses_1"))
        func change(_ seq: Int64, _ edit: (inout Hubloo_V1_Session) -> Void) {
            edit(&current)
            store.apply(sessionEvent(seq, current), from: "m1")
        }
        store.apply(itemEvent(2, ended(5)), from: "m1")

        change(3) { $0.title = "renamed" }
        #expect(store.contextWindow(of: "ses_1") == 1_000_000, "a change of the title tells nothing of it")
        change(4) { $0.settings.model = "haiku" }
        #expect(store.contextWindow(of: "ses_1") == nil, "another model may run another window")
        store.apply(itemEvent(5, ended(5)), from: "m1")
        #expect(store.contextWindow(of: "ses_1") == nil, "the end of a turn read before tells it no more")
        store.apply(itemEvent(6, ended(9)), from: "m1")
        #expect(store.contextWindow(of: "ses_1") == 1_000_000)
        change(7) { $0.state = .starting }
        #expect(store.contextWindow(of: "ses_1") == nil, "the agent starts again")
        await store.disconnect(machine: "m1")
    }

    @Test func aMenuWithoutDefaultsKeepsThoseKnownAndIsAskedAgainSoon() async throws {
        let store = await storeWithSession()
        var now = Date(timeIntervalSince1970: 1_000)
        store.menuClock = { now }
        let answer = { (model: String, running: String) in
            self.http.on(
                "GET", "/v1/sessions/ses_1/models",
                answer: Hubloo_V1_ListModelsResponse.with {
                    $0.models = [.with { $0.id = "opus" }]
                    $0.defaultModel = model
                    $0.defaultEffort = model.isEmpty ? "" : "medium"
                    $0.runningEffort = running
                })
        }
        answer("claude-opus-5-5[1m]", "high")
        await store.refreshModels(for: "ses_1")
        store.apply(sessionEvent(2, session("ses_2")), from: "m1")
        #expect(store.keptRunningEffort(for: "ses_1") == "high")
        #expect(store.keptRunningEffort(for: "ses_2") == nil, "the effort of an agent is its own")

        answer("", "")
        now += Store.menuRefreshInterval
        await store.refreshModels(for: "ses_1")
        #expect(store.keptModelDefaults(for: "ses_1")?.model == "claude-opus-5-5[1m]", "the last known shows")
        #expect(!store.keptModelDefaultsAreCurrent(for: "ses_1"), "they stand in until the machine tells them")
        let asked = http.requests.count
        await store.refreshModels(for: "ses_1")
        #expect(http.requests.count == asked, "not at each request")
        now += Store.menuRetryDelay
        answer("claude-sonnet-5-5", "")
        await store.refreshModels(for: "ses_1")
        #expect(store.keptModelDefaults(for: "ses_1")?.model == "claude-sonnet-5-5", "but soon")
        #expect(store.keptModelDefaultsAreCurrent(for: "ses_1"))
        await store.disconnect(machine: "m1")
    }

    @Test func theDefaultsOfAMachineAndWhetherTheyAreCurrentComeFromOneEntry() async throws {
        let store = await storeWithSession()
        var other = session("ses_2", updated: 10)
        other.cwd = "/elsewhere"
        store.apply(sessionEvent(2, other), from: "m1")
        http.on(
            "GET", "/v1/sessions/ses_1/models",
            answer: Hubloo_V1_ListModelsResponse.with { $0.defaultModel = "claude-opus-5-5" })
        http.on("GET", "/v1/sessions/ses_2/models", answer: Hubloo_V1_ListModelsResponse())
        await store.refreshModels(for: "ses_1")
        await store.refreshModels(for: "ses_2")

        let kept = store.keptMachineModelDefaults(onMachine: "m1")

        #expect(kept?.defaults.model == "claude-opus-5-5")
        #expect(kept?.isCurrent == true, "the folder that holds them told them last")
        #expect(
            !store.keptModelDefaultsAreCurrent(for: "ses_2"),
            "defaults borrowed from another folder are not confirmed for this one")
        await store.disconnect(machine: "m1")
    }

    @Test func aSessionReadsItsDefaultsAndWhetherTheyAreCurrentFromOneEntry() async throws {
        let store = await storeWithSession()
        var now = Date(timeIntervalSince1970: 1_000)
        store.menuClock = { now }
        let answer = { (model: String) in
            self.http.on(
                "GET", "/v1/sessions/ses_1/models",
                answer: Hubloo_V1_ListModelsResponse.with { $0.defaultModel = model })
        }
        answer("claude-opus-5-5")
        await store.refreshModels(for: "ses_1")
        #expect(store.keptSessionModelDefaults(for: "ses_1")?.isCurrent == true)

        http.on("GET", "/v1/sessions/ses_1/models") { _ in throw URLError(.cannotConnectToHost) }
        now += Store.menuRefreshInterval
        await store.refreshModels(for: "ses_1")
        #expect(
            store.keptModelDefaultsAreCurrent(for: "ses_1"),
            "a load that failed changes no entry: the defaults it holds are still the last told")

        answer("")
        now += Store.menuRetryDelay
        await store.refreshModels(for: "ses_1")
        let kept = store.keptSessionModelDefaults(for: "ses_1")
        #expect(kept?.defaults.model == "claude-opus-5-5")
        #expect(kept?.isCurrent == false, "the machine told none since")
        #expect(!store.keptModelDefaultsAreCurrent(for: "ses_1"))
        await store.disconnect(machine: "m1")
    }
}
