import FeatureTesting
import Foundation
import Kit
import Testing

@testable import FeatureCore

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(
    _ id: String, machine: String = PreviewFixtures.machineID, minutesAgo: Double, archived: Bool = false,
    parent: String = ""
) -> Hubloo_V1_Session {
    var session = PreviewFixtures.session(
        id, id, cwd: "/dev/api", state: .done, archived: archived, minutesAgo: minutesAgo, now: now)
    session.machineID = machine
    session.parentSessionID = parent
    return session
}

private func served(_ id: String, family: String, version: String, order: Int32) -> Hubloo_V1_Model {
    .with {
        $0.id = id
        $0.provider = "anthropic"
        $0.family = family
        $0.version = version
        $0.order = order
    }
}

@MainActor
@Suite struct MachineModelsTests {
    @Test func asksTheLatestSessionOfTheMachine() {
        let sessions = [
            session("old", minutesAgo: 60),
            session("new", minutesAgo: 5),
            session("archived", minutesAgo: 1, archived: true),
            session("sub", minutesAgo: 0, parent: "new"),
            session("box", machine: "box", minutesAgo: 0),
            session("a", machine: "m", minutesAgo: 1, archived: true),
        ]
        var snapshot = StoreSnapshot(
            machines: Dictionary(grouping: sessions, by: \.machineID).mapValues { .init(sessions: $0) })
        // The store holds an archived session only once it was opened: its items are cached.
        snapshot.machines["m"]?.items["a"] = []
        let store = Store(snapshot: snapshot)
        #expect(store.latestSessionID(on: PreviewFixtures.machineID) == "new")
        #expect(store.latestSessionID(on: "box") == "box")
        #expect(store.latestSessionID(on: nil) == "box", "any machine: the latest session")
        #expect(store.latestSessionID(on: "m") == "a", "an archived session answers when there is no other")
        #expect(store.latestSessionID(on: "none") == nil)
    }

    @Test func offersTheModelsTheMachineServesInItsOrder() async {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions/ses_1/models",
            answer: Hubloo_V1_ListModelsResponse.with {
                $0.models = [
                    served("sonnet", family: "sonnet", version: "5.5", order: 1),
                    served("opus", family: "opus", version: "5.5", order: 0),
                ]
            })
        let store = await Store.connected(
            machine: PreviewFixtures.machineID, transport: transport, sessions: [session("ses_1", minutesAgo: 1)])

        let models = await MachineModels.load(on: PreviewFixtures.machineID, from: store)
        let options = SettingChoices.modelOptions(keeping: "claude-legacy", served: models)

        #expect(options.dropFirst().map(\.id) == ["opus", "sonnet", "claude-legacy"])
        #expect(options.dropFirst().map(\.title).prefix(2) == ["Opus 5.5", "Sonnet 5.5"])
        #expect(options[1].section == "Claude")
        #expect(await MachineModels.load(on: "other", from: store).isEmpty, "a machine without a session")
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func asksAMachineWhoseSessionsAreAllArchivedThroughItsLatest() async {
        let transport = FakeTransport()
        let archived = session("ses_old", minutesAgo: 30, archived: true)
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [archived] })
        transport.on(
            "GET", "/v1/sessions/ses_old/models",
            answer: Hubloo_V1_ListModelsResponse.with {
                $0.models = [served("opus", family: "opus", version: "5.5", order: 0)]
            })
        // The store loads the sessions not archived only: it holds none of this machine.
        let store = await Store.connected(machine: PreviewFixtures.machineID, transport: transport)
        #expect(store.latestSessionID(on: PreviewFixtures.machineID) == nil)

        let models = await MachineModels.load(on: PreviewFixtures.machineID, from: store)

        #expect(models.map(\.id) == ["opus"])
        #expect(store.session("ses_old")?.archived == true, "the store holds the session it asked through")
        #expect(transport.requests.contains { $0.path == "/v1/sessions?include_archived=true&page_size=1" })
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func fallsBackToTheListOfTheAppWhenTheMachineCannotAnswer() async {
        let store = await Store.connected(
            machine: PreviewFixtures.machineID, transport: FakeTransport(), sessions: [session("ses_1", minutesAgo: 1)])

        let models = await MachineModels.load(on: PreviewFixtures.machineID, from: store)

        #expect(models.isEmpty)
        #expect(SettingChoices.modelOptions(served: models) == SettingChoices.modelOptions())
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func onlyTheFirstAliasOfTheCurrentModelIsChecked() {
        var opus = served("opus", family: "opus", version: "5.5", order: 0)
        opus.resolvedID = "claude-opus-5-5"
        var best = served("best", family: "opus", version: "5.5", order: 1)
        best.resolvedID = "claude-opus-5-5"
        let options = SettingChoices.modelOptions(
            keeping: "claude-opus-5-5", served: [opus, best].map(ModelNaming.choice(for:)))
        #expect(options.dropFirst().map(\.id) == ["claude-opus-5-5", "best"])
    }

    @Test func aSavedAliasKeepsItsNameWhenNoMachineAnswers() {
        let options = SettingChoices.modelOptions(keeping: "opus")
        let alias = options.first { $0.id == "opus" }
        #expect(alias?.title == "Opus")
        #expect(alias?.section == "Claude")
        #expect(options.filter { $0.id == "opus" }.count == 1)
    }

    @Test func theEffortsFollowTheModelTheMachineServes() {
        var opus = served("opus", family: "opus", version: "5.5", order: 0)
        opus.effortLevels = ["low", "high"]
        let models = [ModelNaming.choice(for: opus)]
        #expect(
            SettingChoices.effortOptions(current: "", model: "opus", served: models).dropFirst().map(\.id) == [
                "low", "high",
            ])
        #expect(
            SettingChoices.effortOptions(current: "max", model: "opus", served: models).dropFirst().map(\.id)
                == ["low", "high", "max"], "the current effort stays")
        #expect(
            SettingChoices.effortOptions(current: "", model: "", served: models).dropFirst().count
                == Kit.Effort.allCases.count, "a model not known yet takes every effort")
        #expect(SettingChoices.effortOptions(current: "", model: "opus").dropFirst().count == Kit.Effort.allCases.count)
    }

    @Test func aModelAnAliasStandsForIsNotRepeated() {
        var opus = served("opus", family: "opus", version: "5.5", order: 0)
        opus.resolvedID = "claude-opus-5-5"
        let options = SettingChoices.modelOptions(
            keeping: "claude-opus-5-5", served: [ModelNaming.choice(for: opus)])
        #expect(
            options.dropFirst().map(\.id) == ["claude-opus-5-5"], "the alias is checked for the model it stands for")
        #expect(options.last?.title == "Opus 5.5")
    }

    @Test func theDefaultsOfTheMachineComeWithItsModels() async {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions/ses_1/models",
            answer: Hubloo_V1_ListModelsResponse.with {
                $0.models = [served("opus", family: "opus", version: "5.5", order: 0)]
                $0.defaultModel = "claude-opus-5-5"
                $0.defaultEffort = "medium"
            })
        let store = await Store.connected(
            machine: PreviewFixtures.machineID, transport: transport, sessions: [session("ses_1", minutesAgo: 1)])
        #expect(MachineModels.defaults(on: PreviewFixtures.machineID, from: store) == nil)

        _ = await MachineModels.load(on: PreviewFixtures.machineID, from: store)

        #expect(
            MachineModels.defaults(on: PreviewFixtures.machineID, from: store)
                == ModelDefaults(model: "claude-opus-5-5", effort: "medium"))
        #expect(MachineModels.defaults(on: "other", from: store) == nil)
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func aSettingThatNamesNoModelShowsWhatTheMachineRuns() {
        let opus = ModelNaming.choice(
            for: Hubloo_V1_Model.with {
                $0.id = "opus"
                $0.resolvedID = "claude-opus-5-5"
                $0.family = "opus"
                $0.version = "5.5"
            })
        let defaults = ModelDefaults(model: "claude-opus-5-5[1m]", effort: "medium")

        #expect(ShownSettings.model(named: "", defaults: defaults, in: [opus]) == "Opus 5.5 · 1M")
        #expect(ShownSettings.model(named: "", defaults: defaults, in: []) == "Opus 5.5 · 1M")
        #expect(ShownSettings.model(named: "opus", defaults: defaults, in: [opus]) == "Opus 5.5")
        #expect(ShownSettings.model(named: "", defaults: nil, in: [opus]) == nil, "nothing known, nothing shown")
        let options = SettingChoices.modelOptions(keeping: "", served: [opus], defaults: defaults)
        #expect(options.map(\.id) == ["", "opus"], "the way back to the settings of Claude Code comes first")
        #expect(options.first?.title == "Opus 5.5 · 1M")
        #expect(options.first?.subtitle == "Claude Code config")
        #expect(options.first?.section == "Claude Code config")
        let chosen = SettingChoices.modelOptions(keeping: "opus", served: [opus], defaults: defaults)
        #expect(chosen.map(\.id) == ["", "opus"], "it stays once a model is chosen, the way back")
        #expect(chosen.first?.title == "Opus 5.5 · 1M", "even when another entry reads alike")
        let unknown = SettingChoices.modelOptions(keeping: "", served: [opus])
        #expect(unknown.first?.title == "Claude Code config", "the note alone while the model is not known")
        #expect(unknown.first?.subtitle == nil)
    }

    @Test func theDefaultEffortGoesWithTheDefaultModelOnly() {
        let defaults = ModelDefaults(model: "claude-opus-5-5[1m]", effort: "medium")

        #expect(ShownSettings.effort(named: "", model: "", defaults: defaults, running: nil) == "Medium")
        #expect(ShownSettings.effort(named: "low", model: "", defaults: defaults, running: "high") == "Low")
        #expect(
            ShownSettings.effort(named: "", model: "haiku", defaults: defaults, running: nil) == nil,
            "a chosen model may run another effort than the default one")
        #expect(ShownSettings.effort(named: "", model: "haiku", defaults: defaults, running: "high") == "High")
        #expect(ShownSettings.effort(named: "", model: "", defaults: nil, running: nil) == nil)
    }

    @Test func theEffortMenuOffersTheSettingsOfClaudeCodeFirst() {
        let defaults = ModelDefaults(model: "claude-opus-5-5[1m]", effort: "medium")
        let machine = ShownSettings.machineEffort(model: "", effort: "", defaults: defaults, running: nil)

        let options = SettingChoices.effortOptions(current: "", machine: machine)

        #expect(options.first?.id == "", "checked while the setting names no effort")
        #expect(options.first?.title == "Medium")
        #expect(options.first?.subtitle == "Claude Code config")
        #expect(options.first?.section == "Claude Code config")
        #expect(options.dropFirst().allSatisfy { $0.section == "Effort" }, "the levels sit under their own heading")
        let chosen = SettingChoices.effortOptions(
            current: "high",
            machine: ShownSettings.machineEffort(model: "", effort: "high", defaults: defaults, running: nil))
        #expect(chosen.first?.title == "Medium", "the way back stays once an effort is chosen")
        #expect(
            ShownSettings.machineEffort(model: "haiku", effort: "", defaults: defaults, running: nil) == nil,
            "a chosen model takes no default effort it did not tell")
        #expect(ShownSettings.machineEffort(model: "haiku", effort: "", defaults: defaults, running: "high") == "high")
        #expect(SettingChoices.effortOptions(current: "", machine: nil).first?.title == "Claude Code config")
    }

    @Test func aDefaultTheMachineNoLongerConfirmsShowsInGrey() {
        let defaults = ModelDefaults(model: "claude-opus-5-5", effort: "medium")

        #expect(ShownSettings.modelLabel(named: "", defaults: defaults, current: true, in: []) == .known("Opus 5.5"))
        #expect(
            ShownSettings.modelLabel(named: "", defaults: defaults, current: false, in: []) == .tentative("Opus 5.5"))
        #expect(
            ShownSettings.modelLabel(named: "haiku", defaults: defaults, current: false, in: []) == .known("Haiku"),
            "a chosen model is no default")
        #expect(ShownSettings.modelLabel(named: "", defaults: nil, current: false, in: []) == .known(nil))
        #expect(
            ShownSettings.effortLabel(named: "", model: "", defaults: defaults, current: false) == .tentative("Medium"))
        #expect(
            ShownSettings.effortLabel(named: "high", model: "", defaults: defaults, current: false) == .known("High"))
    }

    @Test func theDefaultsOfAMachineAreAskedAgainUntilItConfirmsThem() async {
        let transport = FakeTransport()
        let answer = { (model: String) in
            transport.on(
                "GET", "/v1/sessions/ses_1/models",
                answer: Hubloo_V1_ListModelsResponse.with {
                    $0.models = [served("opus", family: "opus", version: "5.5", order: 0)]
                    $0.defaultModel = model
                    $0.defaultEffort = model.isEmpty ? "" : "medium"
                })
        }
        answer("claude-opus-5-5")
        let store = await Store.connected(
            machine: PreviewFixtures.machineID, transport: transport, sessions: [session("ses_1", minutesAgo: 1)])
        var now = Date(timeIntervalSince1970: 1_000)
        store.menuClock = { now }
        _ = await MachineModels.load(on: PreviewFixtures.machineID, from: store)
        answer("")
        now += Store.menuRefreshInterval
        var answers = 0

        await MachineModels.loadDefaults(on: PreviewFixtures.machineID, from: store, attempts: 1) { _ in answers += 1 }
        #expect(!MachineModels.defaultsAreCurrent(on: PreviewFixtures.machineID, from: store))
        #expect(MachineModels.defaults(on: PreviewFixtures.machineID, from: store)?.model == "claude-opus-5-5")
        answer("claude-sonnet-5-5")
        now += Store.menuRetryDelay
        let count: ([ModelChoice]) -> Void = { _ in answers += 1 }
        await MachineModels.loadDefaults(
            on: PreviewFixtures.machineID, from: store, attempts: 3, pause: .milliseconds(1), onAnswer: count)

        #expect(MachineModels.defaultsAreCurrent(on: PreviewFixtures.machineID, from: store))
        #expect(MachineModels.defaults(on: PreviewFixtures.machineID, from: store)?.model == "claude-sonnet-5-5")
        #expect(answers == 2, "a machine that confirms its defaults is asked no more")
        await store.disconnect(machine: PreviewFixtures.machineID)
    }

    @Test func theRetryOfTheDefaultsStopsWithItsTask() async {
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions/ses_1/models", answer: Hubloo_V1_ListModelsResponse())
        let store = await Store.connected(
            machine: PreviewFixtures.machineID, transport: transport, sessions: [session("ses_1", minutesAgo: 1)])
        let answered = AsyncStream<Void>.makeStream()
        var answers = 0
        let count: ([ModelChoice]) -> Void = { _ in
            answers += 1
            answered.continuation.yield()
        }

        // A new session asks in the task of the machine it shows: choosing another machine, or
        // leaving, cancels it.
        let asking = Task {
            await MachineModels.loadDefaults(
                on: PreviewFixtures.machineID, from: store, attempts: 4, pause: .seconds(60), onAnswer: count)
        }
        var iterator = answered.stream.makeAsyncIterator()
        _ = await iterator.next()
        asking.cancel()
        await asking.value

        #expect(answers == 1, "a machine that tells no defaults is not asked again once the task ends")
        await store.disconnect(machine: PreviewFixtures.machineID)
    }
}
