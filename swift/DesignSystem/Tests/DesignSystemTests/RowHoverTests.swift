import AppKit
import Testing

@testable import DesignSystem

/// Where the fill of the hit under the pointer is painted among the items of its row: over the
/// surface it stands on, under everything else.
@Suite struct RowHoverTests {
    /// The pixels of a layout drawn at scale 1, the hit at hovered under the pointer.
    private func pixels(_ layout: RowLayout, hovered: Int?) throws -> Pixels {
        let paint = RowPaint(
            layout: layout, origin: .zero, hovered: hovered, isHovered: hovered != nil, selectedRanges: [:],
            appearance: try #require(NSAppearance(named: .aqua)), scale: 1,
            colorSpace: try #require(CGColorSpace(name: CGColorSpace.sRGB)))
        let frame = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)
        let image = try #require(RowPainter.image(of: paint, in: frame))
        return try #require(Pixels(image))
    }

    @Test func aHitInsideACardLightsUpOverItsGrey() throws {
        let copy = CardHeaderButton(symbol: .copy, command: "c", label: "C")
        let card = ConversationLayouts.card(
            header: CardHeader(symbol: .clock, title: "Incident", trailing: [copy]), state: .shown, isOpen: false,
            isSending: false, buttons: [], actions: [], width: 400, locale: Locale(identifier: "en")
        ) { RowLayout(width: $0, height: 40) }
        let index = try #require(card.hits.firstIndex { $0.action == .command("c") })
        let button = card.hits[index].frame

        let still = try pixels(card, hovered: nil)
        let hovered = try pixels(card, hovered: index)

        // Beside the symbol, inside the rounded fill.
        let (column, row) = (Int(button.minX + 2), Int(button.midY))
        #expect(still.rgba(x: column, y: row) != hovered.rgba(x: column, y: row), "the fill shows over the card")
        let aside = Int(button.minX) - 20
        #expect(still.rgba(x: aside, y: row) == hovered.rgba(x: aside, y: row), "the hit alone lights up")
    }

    @Test func theHoverFillStaysUnderTheItemsOfItsHit() throws {
        // A hit on no surface, a fill of its own across half of it: the fill goes over the hover.
        let hit = CGRect(x: 10, y: 10, width: 80, height: 20)
        let mark = CGRect(x: 50, y: 10, width: 40, height: 20)
        let layout = RowLayout(
            width: 100, height: 40, items: [.fill(mark, radius: 0, color: .accentFill)],
            hits: [RowHit(hit, action: .command("c"), label: "C", hoverFill: .fill, radius: 0)])

        let still = try pixels(layout, hovered: nil)
        let hovered = try pixels(layout, hovered: 0)

        #expect(still.alpha(x: 20, y: 20) == 0 && hovered.alpha(x: 20, y: 20) > 0, "the hover fills its hit")
        #expect(still.rgba(x: 70, y: 20) == hovered.rgba(x: 70, y: 20), "under the item over it")
        #expect(hovered.alpha(x: 95, y: 20) == 0, "nothing past the hit")
    }
}
