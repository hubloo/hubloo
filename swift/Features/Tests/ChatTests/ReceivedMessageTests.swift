import AppKit
import Composer
import DesignSystem
import FeatureCore
import Foundation
import Kit
import Testing

@testable import Chat

/// The messages another agent, or the service, sends the agent of a session in place of the user.
@MainActor
@Suite struct ReceivedMessageTests {
    /// A session with a message of the user, one of its orchestrator, one of the service, then one of
    /// each waiting in the queue. The app holds the session of the orchestrator when holdsSender.
    private func model(holdsSender: Bool = true) -> ChatModel {
        var builder = ItemBuilder()
        builder.user("Make the login screen")
        builder.received("Take **the form** first.", from: "Orchestrator", sessionID: "ses_o")
        builder.text("I take the form.")
        builder.received("The execution goes on.", from: "Hubloo")
        builder.user("And the tests", queued: true)
        builder.received("The API changed.", from: "Login API", sessionID: "ses_w", queued: true)
        let session = PreviewFixtures.session(ChatPreviewData.sessionID, "Login screen", cwd: "/repo", state: .working)
        let sender = PreviewFixtures.session("ses_o", "Orchestrator", cwd: "/repo", state: .working)
        let store = Store(
            snapshot: StoreSnapshot(
                machines: [
                    "m": .init(
                        sessions: holdsSender ? [session, sender] : [session], items: [session.id: builder.items],
                        itemScopes: [session.id: .main])
                ]),
            flushInterval: .zero)
        return ChatModel(sessionID: session.id, store: store, commands: NoCommands())
    }

    private func controller(_ model: ChatModel) -> TranscriptTableController {
        let controller = TranscriptTableController(model: model)
        controller.scrollView.frame = CGRect(x: 0, y: 0, width: 900, height: 900)
        controller.frameDidChange()
        controller.document.tile()
        return controller
    }

    private func layout(_ id: String, in controller: TranscriptTableController) throws -> RowLayout {
        let index = try #require(controller.rows.firstIndex { $0.id == id })
        return try #require(controller.document.canvas(at: index), "the row is in view").rowLayout
    }

    @Test func aMessageWithASenderIsAMessageBetweenAgentsSignedByIt() throws {
        let controller = controller(model())
        #expect(
            controller.rows.map(\.id)
                == ["itm_1", "itm_2", "itm_3", "itm_4", "streaming", "queued:itm_5", "queued:itm_6"])
        guard case .user = controller.rows[0] else {
            Issue.record("the message of the user keeps its bubble")
            return
        }
        #expect(
            try layout("itm_2", in: controller).texts.map(\.block.text.string)
                == ["Sent by the orchestrator", "Take the form first."])
        #expect(
            try layout("itm_4", in: controller).texts.map(\.block.text.string)
                == ["Sent by Hubloo", "The execution goes on."])
        #expect(controller.accessibilityText(of: controller.rows[3]) == "Sent by Hubloo\nThe execution goes on.")
    }

    @Test func aMessageWithASenderWaitsInTheQueueWithoutAnyControl() throws {
        let controller = controller(model())
        guard case .queued = controller.rows[5] else {
            Issue.record("the message of the user keeps its bubble and its controls")
            return
        }
        #expect(controller.rows[6].isItem == false)
        let waiting = try layout("queued:itm_6", in: controller)
        #expect(waiting.texts.map(\.block.text.string) == ["Sent by Login API", "The API changed."])
        #expect(waiting.slots.isEmpty)
        #expect(waiting.hits.isEmpty, "the app does not hold the session of its sender")
    }

    @Test func theSenderOpensItsSessionWhileTheAppHoldsIt() throws {
        let model = model()
        var opened: [String] = []
        model.onOpenSender = { opened.append($0) }
        let controller = controller(model)
        let hit = try #require(try layout("itm_2", in: controller).hits.first)
        controller.perform(hit.action, on: "itm_2")
        #expect(opened == ["ses_o"])
        #expect(try layout("itm_4", in: controller).hits.isEmpty, "the service has no session")

        let without = self.controller(self.model(holdsSender: false))
        #expect(try layout("itm_2", in: without).hits.isEmpty)
    }

    @Test func theRewindGoesBackToTheMessagesOfTheUserAlone() {
        #expect(model().rewindCandidates.map(\.id) == ["itm_1"])
    }
}
