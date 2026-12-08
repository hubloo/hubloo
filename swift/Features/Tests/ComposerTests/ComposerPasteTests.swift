import Composer
import DesignSystem
import FeatureCore
import Foundation
import Kit
import Testing

/// How the composer holds a long paste aside as a pill and sends it with the message.
@MainActor
@Suite struct ComposerPasteTests {
    private func model(_ session: Hubloo_V1_Session = Sessions.session()) -> (ComposerModel, RecordingCommands) {
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(session), commands: commands)
        return (model, commands)
    }

    private static func lines(_ count: Int) -> String {
        (1...count).map { "    ligne \($0)" }.joined(separator: "\n")
    }

    @Test func aPasteIsLongPastTenLinesOrEightHundredCharacters() {
        #expect(!PastedSnippet.isLong(Self.lines(10)))
        #expect(!PastedSnippet.isLong(Self.lines(10) + "\n"), "a last line break adds no line")
        #expect(PastedSnippet.isLong(Self.lines(11)))
        #expect(!PastedSnippet.isLong(String(repeating: "a", count: 800)))
        #expect(PastedSnippet.isLong(String(repeating: "a", count: 801)))
    }

    @Test func aPasteCountsItsLines() {
        #expect(PastedSnippet(id: 1, text: "un").lineCount == 1)
        #expect(PastedSnippet(id: 1, text: "un\ndeux").lineCount == 2)
        #expect(PastedSnippet(id: 1, text: "un\ndeux\n").lineCount == 2)
        #expect(PastedSnippet(id: 1, text: Self.lines(240)).lineCount == 240)
    }

    @Test func aShortPasteGoesInTheText() {
        let (model, _) = model()
        #expect(!model.paste("deux lignes\ncollées"))
        #expect(model.pastes.isEmpty)
    }

    @Test func aLongPasteBecomesAPillAndLeavesTheTextAlone() {
        let (model, _) = model()
        model.text = "regarde ce log :"
        #expect(model.paste(Self.lines(40)))
        #expect(model.text == "regarde ce log :")
        #expect(model.pastes.map(\.lineCount) == [40])
        #expect(model.canSend)
    }

    @Test func aPasteAloneCanBeSent() async {
        let (model, commands) = model()
        model.paste(Self.lines(12))
        #expect(model.canSend)
        await model.submit()
        #expect(commands.commands == [.send(Self.lines(12), now: false)])
        #expect(model.pastes.isEmpty)
    }

    @Test func theMessageIsTheTextThenEachPasteWithItsIndentation() async {
        let (model, commands) = model()
        model.text = "  corrige ça \n"
        model.paste("\n\n" + Self.lines(12) + "\n\n")
        model.paste(Self.lines(20))
        await model.submit()
        let expected = "corrige ça\n\n" + Self.lines(12) + "\n\n" + Self.lines(20)
        #expect(commands.commands == [.send(expected, now: false)])
        #expect(model.text.isEmpty)
        #expect(model.pastes.isEmpty)
    }

    @Test func aPasteGoesWithItsTextWhileTheAgentWorks() async {
        let (model, commands) = model(Sessions.session(state: .working))
        model.text = "ensuite"
        model.paste(Self.lines(12))
        await model.submit()
        #expect(commands.commands == [.send("ensuite\n\n" + Self.lines(12), now: false)])
    }

    @Test func aRemovedPasteIsNotSent() async {
        let (model, commands) = model()
        model.text = "salut"
        model.paste(Self.lines(30))
        model.removePaste(model.pastes[0].id)
        #expect(model.pastes.isEmpty)
        await model.submit()
        #expect(commands.commands == [.send("salut", now: false)])
    }

    @Test func anExpandedPasteMovesIntoTheText() {
        let (model, _) = model()
        model.text = "voici :"
        model.paste(Self.lines(30))
        model.paste(Self.lines(15))
        model.expandPaste(model.pastes[0].id)
        #expect(model.text == "voici :\n" + Self.lines(30))
        #expect(model.pastes.map(\.lineCount) == [15])
    }

    @Test func aFailedSendGivesThePastesBack() async {
        let (model, commands) = model()
        commands.failsSending = true
        commands.whileSending = {
            model.text = "et aussi"
            model.paste(Self.lines(11))
        }
        model.text = "bonjour"
        model.paste(Self.lines(12))
        await model.submit()
        #expect(model.text == "bonjour\n\net aussi")
        #expect(model.pastes.map(\.lineCount) == [12, 11])
        #expect(model.sendFailed)
    }

    @Test func removingTheLastPasteOfAFailedSendClearsTheFailure() async {
        let (model, commands) = model()
        commands.failsSending = true
        model.paste(Self.lines(12))
        await model.submit()
        #expect(model.sendFailed)
        model.removePaste(model.pastes[0].id)
        #expect(!model.sendFailed)
    }

    @Test func aPasteGoesWithWhatToChangeInAPlan() async throws {
        let (model, commands) = model(Sessions.session(permission: ("ExitPlanMode", #"{"plan":"1. a"}"#)))
        await model.answer(try #require(model.prompt), with: .revise)
        model.text = "plutôt ceci :"
        model.paste(Self.lines(12))
        await model.submit()
        #expect(commands.commands == [.planBack(requestID: "req_1", feedback: "plutôt ceci :\n\n" + Self.lines(12))])
        #expect(model.pastes.isEmpty)
    }

    @Test func aRefusedPlanRevisionGivesTheTextAndThePastesBack() async throws {
        let (model, commands) = model(Sessions.session(permission: ("ExitPlanMode", #"{"plan":"1. a"}"#)))
        commands.failsPlanBack = true
        await model.answer(try #require(model.prompt), with: .revise)
        model.text = "plutôt ceci :"
        model.paste(Self.lines(12))
        await model.submit()
        #expect(model.text == "plutôt ceci :")
        #expect(model.pastes.map(\.lineCount) == [12])
        #expect(model.isRevisingPlan, "the composer stays over the plan, to send again")
        #expect(model.sendFailed)

        commands.failsPlanBack = false
        await model.retrySend()
        #expect(commands.commands == [.planBack(requestID: "req_1", feedback: "plutôt ceci :\n\n" + Self.lines(12))])
    }

    @Test func undoTakesAPasteBackAndRedoBringsItAgain() {
        let (model, _) = model()
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        model.paste(Self.lines(12), undoManager: undo)
        undo.endUndoGrouping()
        undo.undo()
        #expect(model.pastes.isEmpty)
        undo.redo()
        #expect(model.pastes.map(\.lineCount) == [12])
    }

    @Test func undoBringsARemovedPasteBackInItsPlace() {
        let (model, _) = model()
        model.paste(Self.lines(30))
        model.paste(Self.lines(15))
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        model.removePaste(model.pastes[0].id, undoManager: undo)
        undo.endUndoGrouping()
        #expect(model.pastes.map(\.lineCount) == [15])
        undo.undo()
        #expect(model.pastes.map(\.lineCount) == [30, 15])
        undo.redo()
        #expect(model.pastes.map(\.lineCount) == [15])
    }
}
