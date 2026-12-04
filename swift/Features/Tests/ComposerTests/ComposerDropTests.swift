import FeatureCore
import Foundation
import Testing

@testable import Composer
@testable import Kit

/// How the composer takes the files of a drop or the paperclip: it attaches the images and mentions
/// the other files in its text.
@MainActor
@Suite struct ComposerDropTests {
    private func model() -> ComposerModel {
        ComposerModel(sessionID: Sessions.id, store: Sessions.store(Sessions.session()), commands: RecordingCommands())
    }

    @Test func aDropAttachesTheImagesAndMentionsTheOtherFilesAfterTheText() async {
        let model = model()
        model.text = "why did it crash?"

        model.take(
            DroppedFiles(
                images: [.data(ComposerImageTests.image())],
                others: [URL(fileURLWithPath: "/tmp/Hubloo.ips"), URL(fileURLWithPath: "/tmp/logs")]))
        await model.imagesPrepared()

        #expect(model.images.count == 1)
        #expect(model.text == "why did it crash? @/tmp/Hubloo.ips @/tmp/logs ")
    }

    @Test func aDropOfImagesAloneLeavesTheTextAsItIs() async {
        let model = model()
        model.text = "look"

        model.take(DroppedFiles(images: [.data(ComposerImageTests.image())]))
        await model.imagesPrepared()

        #expect(model.images.count == 1)
        #expect(model.text == "look")
    }
}
