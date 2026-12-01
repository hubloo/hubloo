import Composer
import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

/// The model and the effort the composer shows: always concrete, the default of the machine of a
/// session that names none.
@MainActor
@Suite struct ComposerDefaultsTests {
    private static func composer(of store: Store) -> ComposerModel {
        ComposerModel(sessionID: Sessions.id, store: store, outbox: ComposerOutbox(), commands: RecordingCommands())
    }

    @Test func aSessionThatNamesNoModelShowsTheOneItsMachineRuns() async {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions/ses_1/models",
            answer: Hubloo_V1_ListModelsResponse.with {
                $0.models = [
                    .with {
                        $0.id = "opus"
                        $0.resolvedID = "claude-opus-5-5"
                        $0.family = "opus"
                        $0.version = "5.5"
                        $0.effortLevels = ["low", "medium", "high"]
                    }
                ]
                $0.defaultModel = "claude-opus-5-5[1m]"
                $0.defaultEffort = "medium"
            })
        var unnamed = Sessions.session()
        unnamed.settings.model = ""
        unnamed.settings.effort = ""
        let store = await Store.connected(machine: PreviewFixtures.machineID, transport: transport, sessions: [unnamed])
        let model = Self.composer(of: store)
        #expect(
            model.selection.summary == .known(nil), "nothing is known before the machine answers: a placeholder")

        await model.loadDefaultsIfNeeded(attempts: 1)

        #expect(model.model.isEmpty, "the session still names no model: the settings of the machine decide")
        #expect(model.effort.isEmpty)
        let content = model.selection.content
        #expect(content.summary == .known("Opus 5.5 · Medium"), "no turn told the window yet")
        #expect(content.follows)
        #expect(content.model == "opus", "the alias the model the machine runs stands for is checked")
        #expect(content.models.first?.subtitle == "config")
        #expect(content.efforts.map(\.id) == ["low", "medium", "high"], "the efforts of the model the session runs")
        #expect(content.effort == "medium")
        #expect(
            Self.composer(of: store).selection.summary == .known("Opus 5.5 · Medium"),
            "another composer shows the last known at once")
    }

    @Test func aChosenModelShowsTheEffortItsAgentRuns() async {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions/ses_1/models",
            answer: Hubloo_V1_ListModelsResponse.with {
                $0.defaultModel = "claude-opus-5-5[1m]"
                $0.defaultEffort = "medium"
                $0.runningEffort = "high"
            })
        var haiku = Sessions.session()
        haiku.settings.model = "haiku"
        haiku.settings.effort = ""
        let store = await Store.connected(machine: PreviewFixtures.machineID, transport: transport, sessions: [haiku])
        let model = Self.composer(of: store)

        await model.loadDefaultsIfNeeded(attempts: 1)

        #expect(model.selection.shownEffort == "high", "not the default effort, which goes with the default model")
    }

    @Test func aSessionThatNamesItsModelAsksNothing() async {
        let transport = FakeTransport()
        var named = Sessions.session()
        named.settings.model = "haiku"
        named.settings.effort = "low"
        let store = await Store.connected(machine: PreviewFixtures.machineID, transport: transport, sessions: [named])
        let model = Self.composer(of: store)

        await model.loadDefaultsIfNeeded()

        #expect(model.model == "haiku")
        #expect(model.effort == "low")
        #expect(transport.requests.isEmpty)
    }

    @Test func lastKnownDefaultsAreAskedAgainUntilTheMachineTellsThem() async {
        let transport = FakeTransport()
        let answer = { (model: String) in
            transport.on(
                "GET", "/v1/sessions/ses_1/models",
                answer: Hubloo_V1_ListModelsResponse.with {
                    $0.defaultModel = model
                    $0.defaultEffort = model.isEmpty ? "" : "medium"
                })
        }
        answer("claude-opus-5-5")
        var unnamed = Sessions.session()
        unnamed.settings.model = ""
        unnamed.settings.effort = ""
        let store = await Store.connected(machine: PreviewFixtures.machineID, transport: transport, sessions: [unnamed])
        var now = Date(timeIntervalSince1970: 1_000)
        store.menuClock = { now }
        let model = Self.composer(of: store)
        await model.loadDefaultsIfNeeded(attempts: 1)
        answer("")
        now += Store.menuRefreshInterval

        let asking = Task { await model.loadDefaultsIfNeeded(attempts: 2, pause: .milliseconds(1)) }
        await asking.value
        #expect(model.selection.shownModel == "claude-opus-5-5", "the last known shows while the machine tells none")
        #expect(
            model.selection.summary == .tentative("Opus 5.5 · Medium"), "in grey: the machine no longer confirms it")
        answer("claude-sonnet-5-5")
        now += Store.menuRetryDelay
        await model.loadDefaultsIfNeeded(attempts: 2, pause: .milliseconds(1))

        #expect(model.selection.shownModel == "claude-sonnet-5-5", "the next answer replaces them")
        #expect(model.selection.summary == .known("Sonnet 5.5 · Medium"))
    }
}
