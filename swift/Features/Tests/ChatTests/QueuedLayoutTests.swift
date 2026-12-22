import AppKit
import Composer
import DesignSystem
import FeatureCore
import Kit
import SwiftUI
import Testing

@testable import Chat

/// The messages waiting in the queue of the agent at the end of the conversation, laid out by the
/// conversation itself, offscreen and without a window: each takes the height of its bubble, one
/// under the other.
@MainActor
@Suite struct QueuedLayoutTests {
    static let texts = [
        "OK",
        "Don't code, don't code: it is only to make a list. Stop everything and give me the list of what I "
            + "just told you, please, with every point, one per line, and nothing else at all.",
        "And the tests too",
    ]

    /// The message the agent works on, longer than a line of the conversation.
    static let sent = "Make the list of what I said, please. " + String(repeating: "With every point of it. ", count: 9)

    /// A conversation in a view of the given width, whose agent works with the texts waiting in its
    /// queue.
    private func conversation(width: CGFloat = 900) -> TranscriptTableController {
        var builder = ItemBuilder()
        builder.user(Self.sent)
        builder.text("I look at the notes.")
        for text in Self.texts { builder.user(text, queued: true) }
        let session = PreviewFixtures.session(ChatPreviewData.sessionID, "Liste", cwd: "/repo", state: .working)
        let store = Store(
            snapshot: StoreSnapshot(
                machines: [
                    "m": .init(
                        sessions: [session], items: [session.id: builder.items],
                        itemScopes: [session.id: .main])
                ]),
            flushInterval: .zero)
        let model = ChatModel(sessionID: session.id, store: store, commands: NoCommands())
        let controller = TranscriptTableController(model: model)
        controller.scrollView.frame = CGRect(x: 0, y: 0, width: width, height: 900)
        controller.frameDidChange()
        controller.document.tile()
        return controller
    }

    /// The height SwiftUI gives a bubble of text in width.
    private func bubbleHeight(_ text: String, width: CGFloat, span: BubbleSpan = .share) -> CGFloat {
        let bubble = QueuedMessageBubble(text, span: span, onSendNow: {}, onEdit: {}, onRemove: {})
        let fitting = NSHostingController(rootView: bubble).sizeThatFits(
            in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return ceil(fitting.height)
    }

    @Test func messagesWaitingStackOneUnderTheOtherEachAtItsHeight() throws {
        let controller = conversation()
        let document = controller.document
        let queued = controller.rows.indices.filter { controller.rows[$0].id.hasPrefix("queued:") }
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

    @Test func theMessagesOfTheUserTakeTheSpanOfTheConversationAtOnce() throws {
        let controller = conversation(width: Size.taskChat)
        let width = controller.width
        /// The bubble of the message sent, as the conversation shows it, and the heights of those waiting.
        func shown() throws -> (sent: CGRect, waiting: [CGFloat]) {
            controller.document.tile()
            let index = try #require(controller.rows.firstIndex { if case .user = $0 { true } else { false } })
            let layout = try #require(controller.layout(of: controller.rows[index].id))
            let bubble = layout.items.compactMap { item -> CGRect? in
                if case .bubble(let rect, _) = item { rect } else { nil }
            }.first
            let waiting = controller.rows.filter { $0.id.hasPrefix("queued:") }
            return (try #require(bubble), waiting.compactMap { controller.infos[$0.id]?.height })
        }
        let share = try shown()
        #expect(share.sent.width <= Size.bubble(in: width) + 0.5)
        #expect(share.waiting == Self.texts.map { bubbleHeight($0, width: width) })

        controller.configure(readingSize: .medium, zoom: .actualSize, bubbleSpan: .whole, bottomInset: 0)

        let whole = try shown()
        #expect(whole.sent.width > Size.bubble(in: width) + 0.5)
        #expect(whole.sent.width <= width + 0.5)
        #expect(whole.waiting == Self.texts.map { bubbleHeight($0, width: width, span: .whole) })
        #expect(whole.waiting[1] < share.waiting[1], "the long message wraps over fewer lines")

        controller.configure(readingSize: .medium, zoom: .actualSize, bubbleSpan: .share, bottomInset: 0)
        #expect(try shown() == share)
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
