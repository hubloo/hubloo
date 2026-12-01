import AppKit
import Composer
import DesignSystem
import FeatureCore
import Kit
import SwiftUI
import Testing

@testable import Chat

/// The messages waiting at the end of the conversation, laid out by the conversation itself,
/// offscreen and without a window: each takes the height of its bubble, one under the other.
@MainActor
@Suite struct QueuedLayoutTests {
    static let texts = [
        "OK",
        "Don't code, don't code: it is only to make a list. Stop everything and give me the list of what I "
            + "just told you, please, with every point, one per line, and nothing else at all.",
        "And the tests too",
    ]

    /// A conversation in a view of 900 points, whose agent works with the texts waiting.
    private func conversation() -> TranscriptTableController {
        var builder = ItemBuilder()
        builder.user("Make the list")
        builder.text("I look at the notes.")
        let session = PreviewFixtures.session(ChatPreviewData.sessionID, "Liste", cwd: "/repo", state: .working)
        let store = Store(
            snapshot: StoreSnapshot(
                machines: [
                    "m": .init(
                        sessions: [session], items: [session.id: builder.items],
                        itemScopes: [session.id: .main])
                ]),
            flushInterval: .zero)
        let outbox = ComposerOutbox()
        for text in Self.texts { outbox.enqueue(text, in: session.id) }
        let model = ChatModel(sessionID: session.id, store: store, outbox: outbox, commands: NoCommands())
        let controller = TranscriptTableController(model: model)
        controller.scrollView.frame = CGRect(x: 0, y: 0, width: 900, height: 900)
        controller.frameDidChange()
        controller.document.tile()
        return controller
    }

    /// The height SwiftUI gives a bubble of text in width.
    private func bubbleHeight(_ text: String, width: CGFloat) -> CGFloat {
        let bubble = QueuedMessageBubble(text, onSendNow: {}, onCancel: {})
        let fitting = NSHostingController(rootView: bubble).sizeThatFits(
            in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return ceil(fitting.height)
    }

    @Test func messagesWaitingStackOneUnderTheOtherEachAtItsHeight() throws {
        let controller = conversation()
        let document = controller.document
        let queued = controller.rows.indices.filter {
            if case .queued = controller.rows[$0] { true } else { false }
        }
        try #require(queued.count == Self.texts.count)

        var bottom = -CGFloat.greatestFiniteMagnitude
        var heights: [CGFloat] = []
        for (index, text) in zip(queued, Self.texts) {
            let canvas = try #require(document.canvas(at: index), "the rows at the end are in view")
            let bubble = try #require(canvas.hostedViews.first)
            let frame = bubble.convert(bubble.bounds, to: document)
            #expect(frame.height == bubbleHeight(text, width: controller.width), "\(text) takes its height")
            #expect(document.frame(of: index).contains(frame), "\(text) stays in its row")
            #expect(frame.minY >= bottom, "\(text) starts below the message before it")
            bottom = frame.maxY
            heights.append(frame.height)
        }
        #expect(heights[1] > heights[0], "the long message wraps over several lines")
    }

    @Test func aViewOfItsOwnTakesTheHeightSwiftUIGivesIt() {
        let controller = conversation()
        let view = { AnyView(Text(verbatim: "One line").padding(Spacing.l)) }

        let height = controller.hostedHeight(key: "detail:x", content: 1, view: view)

        let fitting = NSHostingController(rootView: view()).sizeThatFits(
            in: CGSize(width: controller.width, height: .greatestFiniteMagnitude))
        #expect(height > 0)
        #expect(height == ceil(fitting.height))
    }
}
