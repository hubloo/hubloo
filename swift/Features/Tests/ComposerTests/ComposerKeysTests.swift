import DesignSystem
import Kit
import Testing

@testable import Composer

@MainActor
@Suite struct ComposerKeysTests {
    private func model(_ session: Hubloo_V1_Session, items: [Hubloo_V1_Item] = []) -> ComposerModel {
        ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(session, items: items), outbox: ComposerOutbox(),
            commands: RecordingCommands())
    }

    @Test func escapeStopsOnlyAnAgentThatWorks() {
        #expect(model(Sessions.session(state: .working)).stopsOnEscape)
        #expect(!model(Sessions.session()).stopsOnEscape)
    }

    @Test func anOpenListTakesEscapeBeforeTheStop() async {
        let items = [Sessions.toolCall("Skill", input: #"{"skill":"review"}"#)]
        let model = model(Sessions.session(state: .working), items: items)
        model.text = "/re"
        await model.refreshSuggestions()
        #expect(!model.suggestions.isEmpty)
        #expect(!model.stopsOnEscape)
    }

    @Test func aPlanBeingRevisedTakesEscapeBeforeTheStop() async {
        let commands = RecordingCommands()
        let session = Sessions.session(state: .working, permission: ("ExitPlanMode", #"{"plan":"1. a"}"#))
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(session), outbox: ComposerOutbox(), commands: commands)
        #expect(model.stopsOnEscape)
        if let prompt = model.prompt { await model.answer(prompt, with: .revise) }
        #expect(!model.stopsOnEscape)
        #expect(await model.escape())
        #expect(!commands.commands.contains(.interrupt))
        #expect(model.stopsOnEscape)
    }

    @Test func returnGivesThePrimaryAnswerOfTheDock() {
        var answers: [String] = []
        let actions = [
            DockAction(id: "allow", title: "Autoriser", isPrimary: true, key: .return) { answers.append("allow") },
            DockAction(id: "refuse", title: "Refuser", key: .escape) { answers.append("refuse") },
        ]
        DockKeys.validation(in: actions)?()
        #expect(answers == ["allow"])
    }

    @Test func returnGivesNothingWhileNoAnswerIsPrimary() {
        let actions = [
            DockAction(id: "answer", title: "Répondre", key: .return) {},
            DockAction(id: "always", title: "Toujours", isPrimary: true) {},
        ]
        #expect(DockKeys.validation(in: actions) == nil)
    }
}
