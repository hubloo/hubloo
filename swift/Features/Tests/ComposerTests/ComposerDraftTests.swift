import FeatureCore
import Foundation
import Kit
import Testing

@testable import Composer

/// How the composer of a session gets back what it held and had not sent, as its chat shows again
/// after the user went to another session.
@MainActor
@Suite struct ComposerDraftTests {
    private let drafts = ComposerDrafts()
    private let store = Sessions.store(Sessions.session())
    private let commands = RecordingCommands()

    /// The composer of the session sessionID, as its chat builds it each time it shows.
    private func composer(of sessionID: String = Sessions.id) -> ComposerModel {
        ComposerModel(sessionID: sessionID, store: store, commands: commands, drafts: drafts)
    }

    private static let log = (1...40).map { "ligne \($0)" }.joined(separator: "\n")

    @Test func aComposerBuiltAgainGetsBackItsTextItsPastesAndItsImages() async {
        let left = composer()
        left.text = "Regarde ce log et cette capture :"
        left.paste(Self.log)
        left.attach([.data(ComposerImageTests.image())])
        await left.imagesPrepared()
        #expect(left.images.count == 1)

        let back = composer()
        #expect(back.text == "Regarde ce log et cette capture :")
        #expect(back.pastes == left.pastes)
        #expect(back.images == left.images)
        #expect(back.canSend)
    }

    @Test func aDraftComesBackWholeEvenOnceShownAgainAndLeftUntouched() async {
        let left = composer()
        left.paste(Self.log)
        left.attach([.data(ComposerImageTests.image())])
        await left.imagesPrepared()
        left.text = "Le texte"

        _ = composer()
        let back = composer()
        #expect(back.text == "Le texte")
        #expect(back.pastes.count == 1)
        #expect(back.images.count == 1)
    }

    @Test func aPasteAfterTheDraftCameBackTakesTheNextNumber() {
        let left = composer()
        left.paste(Self.log)
        left.paste(Self.log + "\nfin")

        let back = composer()
        back.paste(Self.log + "\nencore")
        #expect(back.pastes.map(\.id) == [1, 2, 3])
    }

    @Test func eachSessionGetsBackItsOwnDraft() {
        composer().text = "Pour la première"
        composer(of: "ses_2").text = "Pour la seconde"

        #expect(composer().text == "Pour la première")
        #expect(composer(of: "ses_2").text == "Pour la seconde")
        #expect(composer(of: "ses_3").text.isEmpty)
    }

    @Test func aSentMessageLeavesNoDraft() async {
        let left = composer()
        left.text = "Envoie-le"
        left.paste(Self.log)
        await left.submit()

        #expect(commands.commands.count == 1)
        #expect(drafts.draft(of: Sessions.id) == nil)
        let back = composer()
        #expect(back.text.isEmpty)
        #expect(back.pastes.isEmpty)
    }

    @Test func aMessageThatDidNotGoThroughStaysInTheDraft() async {
        commands.failsSending = true
        let left = composer()
        left.text = "Pas parti"
        await left.submit()

        #expect(composer().text == "Pas parti")
    }

    @Test func anImageTakenOutLeavesTheDraft() async throws {
        let left = composer()
        left.attach([.data(ComposerImageTests.image())])
        await left.imagesPrepared()
        let image = try #require(left.images.first)
        left.removeImage(image.id)

        #expect(drafts.draft(of: Sessions.id) == nil)
        #expect(composer().images.isEmpty)
    }
}
