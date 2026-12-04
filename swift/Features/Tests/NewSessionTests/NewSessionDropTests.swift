import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import NewSession

/// How the first message of a new session takes the files dropped on the window or picked by the
/// paperclip: the images attached, the other files mentioned in its text.
@MainActor @Suite struct NewSessionDropTests {
    private func ready() -> NewSessionModel {
        let model = NewSessionModel()
        model.machineID = "mac"
        model.folder = "/Users/me/dev/api"
        model.text = "Regarde"
        return model
    }

    @Test func attachesTheImagesOfADropAndMentionsItsOtherFiles() async {
        let model = ready()

        model.take(
            DroppedFiles(
                images: [.data(SyntheticImages.jpeg(width: 64, height: 48))],
                others: [URL(fileURLWithPath: "/Users/me/dev/api/notes.md")]))
        await model.attachments.prepared()

        #expect(model.text == "Regarde @/Users/me/dev/api/notes.md ")
        #expect(model.attachments.images.count == 1)
    }

    @Test func aSentMessageTakesNoDrop() async {
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        answersMachine(transport)
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        let model = ready()
        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()),
            pins: NoPinnedKeys())

        model.take(
            DroppedFiles(
                images: [.data(SyntheticImages.jpeg(width: 64, height: 48))],
                others: [URL(fileURLWithPath: "/Users/me/dev/api/notes.md")]))
        await model.attachments.prepared()

        #expect(model.phase == .created("ses_1"))
        #expect(model.text.isEmpty)
        #expect(!model.attachments.holdsAny)
        await store.disconnect(machine: "mac")
    }
}
