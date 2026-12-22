import AppKit
import SwiftUI
import Testing

@testable import DesignSystem

/// The bubble of a message of the user in a conversation it may run across whole, as the small chat of
/// a task is: laid out by the conversation, and by SwiftUI for a message on its way or waiting.
@Suite struct BubbleSpanTests {
    /// The bubble of a message of the user of the given text.
    private func bubble(of text: String, width: CGFloat, span: BubbleSpan) throws -> CGRect {
        let layout = ConversationLayouts.userMessage(
            text: text, pastedLineCount: nil, actions: [], showsActions: false, width: width, span: span)
        return try #require(
            layout.items.compactMap { item -> CGRect? in
                if case .bubble(let rect, _) = item { rect } else { nil }
            }.first)
    }

    @Test(arguments: [CGFloat(264), 404])
    func aLongMessageKeepsNoGapOnItsLeft(width: CGFloat) throws {
        let text = String(repeating: "A long message that fills its bubble. ", count: 40)
        let whole = try bubble(of: text, width: width, span: .whole)
        #expect(abs(whole.maxX - width) < 0.5)
        #expect(whole.minX >= -0.5)
        #expect(whole.minX < Size.bubbleIndent / 2, "the text wraps short of the end by a word at most: \(whole)")
        let share = try bubble(of: text, width: width, span: .share)
        #expect(share.minX >= Size.bubbleIndent - 0.5)
    }

    @Test func aShortMessageStaysAsWideAsItsText() throws {
        #expect(try bubble(of: "OK", width: 404, span: .whole) == bubble(of: "OK", width: 404, span: .share))
    }

    @MainActor
    @Test func theRowOfABubbleGivesItTheSameRoom() {
        for (span, width) in [(BubbleSpan.share, Size.bubble(in: 400)), (.whole, 400)] {
            var measured = CGFloat.zero
            let row = BubbleRow(span: span) {
                Color.clear.frame(height: 30)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { measured = $0 }
            }
            let host = NSHostingView(rootView: row)
            host.frame = CGRect(x: 0, y: 0, width: 400, height: 30)
            host.layoutSubtreeIfNeeded()
            #expect(measured == width, "\(span)")
        }
    }
}
