import Composer
import DesignSystem
import Kit
import Testing

/// What the composer says of a message that did not go through, and how it sends it again.
@MainActor
@Suite struct ComposerSendFailureTests {
    private func model(
        _ session: Hubloo_V1_Session, items: [Hubloo_V1_Item] = []
    ) -> (ComposerModel, RecordingCommands) {
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(session, items: items),
            commands: commands)
        return (model, commands)
    }

    @Test func aRetrySendsTheTextRatherThanAnEntryOfAList() async {
        let items = [Sessions.toolCall("Skill", input: #"{"skill":"review"}"#)]
        let (model, commands) = model(Sessions.session(), items: items)
        model.text = "/re"
        await model.refreshSuggestions()
        #expect(!model.suggestions.isEmpty)

        await model.retrySend()

        #expect(model.suggestions.isEmpty)
        #expect(commands.commands.count == 1, "the text went as it was")
        #expect(model.text.isEmpty)
    }

    /// The message given back after a failure goes again under its identifier, which the service
    /// takes once even when it kept the message the first time; another text is another message.
    @Test func aRetrySendsTheMessageGivenBackUnderItsIdentifier() async throws {
        let (model, commands) = model(Sessions.session())
        commands.failsSending = true
        model.text = "bonjour"
        await model.submit()
        let first = try #require(commands.clientMessageIDs.first ?? nil)

        commands.failsSending = false
        await model.retrySend()
        #expect(commands.clientMessageIDs.last == first, "the same message goes under the same identifier")

        model.text = "bonjour"
        await model.submit()
        #expect(commands.clientMessageIDs.last != first, "a message sent anew goes under a new identifier")
    }

    @Test func anEditedMessageGivenBackGoesUnderANewIdentifier() async throws {
        let (model, commands) = model(Sessions.session())
        commands.failsSending = true
        model.text = "bonjour"
        await model.submit()
        let first = try #require(commands.clientMessageIDs.first ?? nil)

        commands.failsSending = false
        model.text = "bonsoir"
        await model.retrySend()

        #expect(commands.clientMessageIDs.count == 2)
        #expect(commands.clientMessageIDs.last != first)
    }

    @Test func aFailedSendKeepsWhatWasTypedMeanwhile() async {
        let (model, commands) = model(Sessions.session())
        commands.failsSending = true
        commands.whileSending = { model.text = "et aussi" }
        model.text = "bonjour"
        await model.submit()
        #expect(model.text == "bonjour\n\net aussi")
        #expect(model.sendFailed)
    }

    @Test func theFailureOfASendLastsUntilItIsSentAgainOrCleared() async {
        let (model, commands) = model(Sessions.session())
        commands.failsSending = true
        model.text = "bonjour"
        await model.submit()
        model.text = "bonjour !"
        #expect(model.sendFailed, "editing the text keeps the failure")

        commands.failsSending = false
        await model.submit()
        #expect(!model.sendFailed)
        #expect(model.text.isEmpty)

        commands.failsSending = true
        model.text = "encore"
        await model.submit()
        model.text = "  "
        #expect(!model.sendFailed, "a cleared composer has nothing left to send")
    }
}
