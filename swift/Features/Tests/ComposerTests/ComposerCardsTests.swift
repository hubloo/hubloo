import Composer
import Kit
import Testing

/// What a message of the composer answers of the cards the agent asks with.
@MainActor
@Suite struct ComposerCardsTests {
    private func model() -> (ComposerModel, RecordingCommands) {
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(Sessions.session(state: .waiting)), commands: commands)
        return (model, commands)
    }

    @Test func aMessageNamesTheCardsTheChatShowsWaiting() async {
        let (model, commands) = model()
        model.waitingCardIDs = { ["crd_1", "crd_4"] }

        model.text = "Only on staging"
        await model.submit()

        #expect(commands.commands == [.send("Only on staging", now: false)])
        #expect(commands.answeredCards == [["crd_1", "crd_4"]])
    }

    @Test func aComposerWithoutAChatNamesNoCard() async {
        let (model, commands) = model()

        model.text = "hello"
        await model.submit()

        #expect(commands.answeredCards == [[]])
    }
}
