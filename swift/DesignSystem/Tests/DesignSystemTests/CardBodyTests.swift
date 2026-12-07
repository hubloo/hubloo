import AppKit
import Testing

@testable import DesignSystem

/// The pieces the bodies of cards share: the slot of a hosted body, the well, labels and values.
@Suite struct CardBodyTests {
    private let width: CGFloat = 512
    private let english = Locale(identifier: "en")

    /// A filled rectangle a layout draws.
    private struct Fill {
        let frame: CGRect
        let radius: CGFloat
        let color: NativeColor
    }

    private func fills(_ layout: RowLayout) -> [Fill] {
        layout.items.compactMap { item in
            if case .fill(let frame, let radius, let color) = item {
                Fill(frame: frame, radius: radius, color: color)
            } else {
                nil
            }
        }
    }

    @Test func aSlotShowsItsPosterUntilActivated() throws {
        let poster = RowLayout(
            width: width, height: 120,
            items: [.fill(CGRect(x: 0, y: 0, width: width, height: 120), radius: 0, color: .surfaceWell)])

        let inactive = CardBody.slot(
            entryID: "itm_1", height: 200, poster: poster, isActive: false, width: width, locale: english)
        #expect(inactive.slots.isEmpty)
        #expect(inactive.hits.map(\.action) == [.command(CardCommand.activate)])
        #expect(inactive.hits.first?.frame == CGRect(x: 0, y: 0, width: width, height: 120))
        #expect(inactive.height == 120)
        #expect(fills(inactive).count == 1)

        let active = CardBody.slot(
            entryID: "itm_1", height: 200, poster: poster, isActive: true, width: width, locale: english)
        #expect(active.slots == [RowSlot(key: "card:itm_1", frame: CGRect(x: 0, y: 0, width: width, height: 200))])
        #expect(active.hits.isEmpty)
        #expect(active.height == 200)
        #expect(fills(active).count == 1, "the poster stays under the view until it draws")
    }

    @Test func aWellHugsWhatItHolds() throws {
        let inner = RowLayout(
            width: 100, height: 30,
            items: [.fill(CGRect(x: 0, y: 0, width: 100, height: 30), radius: 0, color: .fill)])

        let well = CardBody.well(inner, width: 300)

        #expect(well.height == 30 + Spacing.xxs * 2)
        let fills = fills(well)
        #expect(fills.first?.frame == CGRect(x: 0, y: 0, width: 100 + Spacing.s * 2, height: well.height))
        #expect(fills.first?.radius == Radius.tight)
        #expect(fills.first?.color == .fill)
        #expect(fills.last?.frame.origin == CGPoint(x: Spacing.s, y: Spacing.xxs))
        let wide = RowLayout(
            width: 400, height: 30,
            items: [.fill(CGRect(x: 0, y: 0, width: 400, height: 30), radius: 0, color: .fill)])
        #expect(CardBody.well(wide, width: 300).items.first?.frame.width == 300, "never wider than its width")
        #expect(CardBody.well(RowLayout(width: 100, height: 0), width: 300).items.isEmpty, "nothing drawn when empty")
    }

    @Test func keyValuesLineTheirValuesUp() {
        let layout = CardBody.keyValues(
            [("Branch", "feat/idle-compaction", mono: true), ("Commits", "4", mono: false)], width: 400)

        let texts = layout.texts
        #expect(texts.map(\.block.text.string) == ["Branch", "feat/idle-compaction", "Commits", "4"])
        #expect(texts[1].origin.x == texts[3].origin.x, "the values start in one column")
        #expect(texts[1].origin.x > texts[0].origin.x + texts[0].block.size.width)
        #expect(texts[0].origin.x == 0 && texts[2].origin.x == 0, "the labels start under the title")
        #expect(texts[2].origin.y == texts[0].origin.y + texts[0].block.size.height + Spacing.xxxs, "tight rows")
        #expect(layout.height >= texts[3].origin.y + texts[3].block.size.height)
    }
}
