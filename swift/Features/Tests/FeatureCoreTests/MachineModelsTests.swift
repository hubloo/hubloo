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
        let store = Store(
            snapshot: StoreSnapshot(
                machines: Dictionary(grouping: sessions, by: \.machineID).mapValues { .init(sessions: $0) }))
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

        #expect(options.map(\.id) == ["", "opus", "sonnet", "claude-legacy"])
        #expect(options.map(\.title).prefix(3) == ["Par défaut", "Opus 5.5", "Sonnet 5.5"])
        #expect(options[1].section == "Claude")
        #expect(await MachineModels.load(on: "other", from: store).isEmpty, "a machine without a session")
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
        #expect(options.map(\.id) == ["", "claude-opus-5-5", "best"])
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
            SettingChoices.effortOptions(current: "", model: "opus", served: models).map(\.id) == ["", "low", "high"])
        #expect(
            SettingChoices.effortOptions(current: "max", model: "opus", served: models).map(\.id)
                == ["", "low", "high", "max"], "the current effort stays")
        #expect(
            SettingChoices.effortOptions(current: "", model: "", served: models).count
                == Kit.Effort.allCases.count + 1, "the default model takes every effort")
        #expect(SettingChoices.effortOptions(current: "", model: "opus").count == Kit.Effort.allCases.count + 1)
    }

    @Test func aModelAnAliasStandsForIsNotRepeated() {
        var opus = served("opus", family: "opus", version: "5.5", order: 0)
        opus.resolvedID = "claude-opus-5-5"
        let options = SettingChoices.modelOptions(
            keeping: "claude-opus-5-5", served: [ModelNaming.choice(for: opus)])
        #expect(options.map(\.id) == ["", "claude-opus-5-5"], "the alias is checked for the model it stands for")
        #expect(options.last?.title == "Opus 5.5")
    }
}
