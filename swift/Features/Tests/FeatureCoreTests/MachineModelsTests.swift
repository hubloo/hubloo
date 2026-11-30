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
        ]
        #expect(MachineModels.session(on: PreviewFixtures.machineID, among: sessions) == "new")
        #expect(MachineModels.session(on: "box", among: sessions) == "box")
        #expect(MachineModels.session(on: nil, among: sessions) == "box", "any machine: the latest session")
        #expect(
            MachineModels.session(on: "m", among: [session("a", machine: "m", minutesAgo: 1, archived: true)]) == "a",
            "an archived session answers when there is no other")
        #expect(MachineModels.session(on: "none", among: sessions) == nil)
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

        #expect(options.map(\.id) == ["", "claude-legacy", "opus", "sonnet"])
        #expect(options.map(\.title).suffix(2) == ["Opus 5.5", "Sonnet 5.5"])
        #expect(options.last?.section == "Claude")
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

    @Test func aModelAnAliasStandsForIsNotRepeated() {
        var opus = served("opus", family: "opus", version: "5.5", order: 0)
        opus.resolvedID = "claude-opus-5-5"
        let options = SettingChoices.modelOptions(
            keeping: "claude-opus-5-5", served: [ModelNaming.choice(for: opus)])
        #expect(options.map(\.id) == ["", "claude-opus-5-5"], "the alias is checked for the model it stands for")
        #expect(options.last?.title == "Opus 5.5")
    }
}
