import AppKit
import Testing

@testable import DesignSystem

@Suite struct MetricsTests {
    @Test func spacingsGrow() {
        let scale = [Spacing.xxs, Spacing.xs, Spacing.s, Spacing.m, Spacing.l, Spacing.xl]
        #expect(scale == scale.sorted())
    }

    @Test func radiiGrow() {
        #expect(Radius.small < Radius.card)
        #expect(Radius.card < Radius.pill)
    }

    @Test func aBubbleTakesAShareOfTheConversationLeavingItsIndent() {
        // A narrow conversation keeps the indent on the left of a bubble, a wide one its share.
        #expect(Size.bubble(in: 200) == 200 - Size.bubbleIndent)
        #expect(Size.bubble(in: 2_000) == 2_000 * Size.bubbleShare)
        for width: CGFloat in [200, 392, 720, 1_000, 2_512] {
            let bubble = Size.bubble(in: width)
            #expect(bubble <= width * Size.bubbleShare)
            #expect(width - bubble >= Size.bubbleIndent)
        }
    }

    @Test func aBubbleOfWholeSpanTakesTheConversation() {
        for width: CGFloat in [200, 288, 720] { #expect(Size.bubble(in: width, span: .whole) == width) }
        #expect(Size.bubble(in: 0, span: .whole) == 1)
    }

    @Test func iconSlotsGrowWithTheirIcons() {
        let slots = IconSize.allCases.map(\.slot)
        #expect(slots == slots.sorted())
        for size in IconSize.allCases {
            #expect(size.slot > size.points)
        }
    }

    @Test(arguments: [
        (IconSize.medium, ToolKind.allCases.map(\.symbol)),
        (IconSize.small, [Symbol.folder, .branch, .book, .sessions, .pullRequest]),
    ])
    func everyLeadingIconFitsItsSlot(size: IconSize, symbols: [Symbol]) throws {
        for symbol in symbols {
            let configuration = NSImage.SymbolConfiguration(pointSize: size.points, weight: .medium)
            let image = try #require(
                NSImage(systemSymbolName: symbol.rawValue, accessibilityDescription: nil)?
                    .withSymbolConfiguration(configuration))
            #expect(image.alignmentRect.width <= size.slot, "\(symbol.rawValue) is \(image.alignmentRect.width) wide")
        }
    }
}
