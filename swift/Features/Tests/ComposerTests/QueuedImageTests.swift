import Foundation
import Kit
import Testing

@testable import Composer
@testable import FeatureCore

/// The images of a message waiting in the queue of the agent: previewed, and back in the composer
/// when the message is edited.
@MainActor
@Suite struct QueuedImageTests {
    /// A session at work with a message waiting in the queue of its agent, its image previewed.
    private func waiting() throws -> (ComposerModel, RecordingCommands) {
        var item = Hubloo_V1_Item()
        item.id = "itm_2"
        item.sessionID = Sessions.id
        item.position = 2
        item.userMessage = .with {
            $0.clientMessageID = "msg_2"
            $0.text = "and this one"
            $0.queued = true
            $0.images = [
                .with {
                    $0.mediaType = "image/jpeg"; $0.data = ComposerImageTests.image(width: 8, as: .jpeg)
                }
            ]
        }
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(Sessions.session(state: .working), items: [item]),
            commands: commands)
        try #require(model.queuedMessages.map(\.images.count) == [1])
        return (model, commands)
    }

    @Test func aMessageWaitingComesBackToEditWithTheImagesItWasSentWith() async throws {
        let (model, commands) = try waiting()
        let sent = try #require(PastedImage.data(ComposerImageTests.image(width: 20)).prepared())
        commands.imagesSent["msg_2"] = [sent.image]

        await model.edit(model.queuedMessages[0])

        #expect(model.text == "and this one")
        #expect(model.images.map(\.image) == [sent.image])
        #expect(model.images.map(\.isPreview) == [false], "the image goes as it was sent")
        #expect(commands.imagesSent.isEmpty)
    }

    @Test func aMessageWaitingWhoseImagesAreGoneComesBackWithTheirPreviews() async throws {
        let (model, _) = try waiting()
        model.text = "et aussi"

        await model.edit(model.queuedMessages[0])
        await model.imagesPrepared()

        #expect(model.text == "et aussi\n\nand this one", "what the composer held stays first")
        #expect(model.images.map(\.image.mediaType) == ["image/jpeg"])
        #expect(model.images.map(\.image.width) == [8])
        #expect(model.images.map(\.isPreview) == [true], "its chip says it goes at reduced size")
    }

    @Test func aMessageWaitingRemovedLetsGoOfItsImages() async throws {
        let (model, commands) = try waiting()
        let sent = try #require(PastedImage.data(ComposerImageTests.image()).prepared())
        commands.imagesSent["msg_2"] = [sent.image]

        await model.remove(model.queuedMessages[0])

        #expect(commands.commands == [.withdraw("msg_2")])
        #expect(commands.imagesSent.isEmpty)
        #expect(model.images.isEmpty)
    }
}
