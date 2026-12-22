import AppKit
import Testing

@testable import DesignSystem

/// A text laid on a background, the background being a translucent fill over a surface when
/// `fill` is set: a selected row, an open chip, a line of a diff.
struct ContrastPair: Sendable, CustomTestStringConvertible {
    let name: String
    let text: Swatch
    let background: Swatch
    let fill: Swatch?

    var testDescription: String { name }

    func contrast(dark: Bool) -> Double {
        let base = dark ? background.dark : background.light
        let ground = fill.map { (dark ? $0.dark : $0.light).composited(over: base) } ?? base
        return (dark ? text.dark : text.light).contrast(with: ground)
    }
}

/// A background a text is laid on, with the translucent fill above it if any.
private struct Ground {
    let name: String
    let swatch: Swatch
    let fill: Swatch?
}

@Suite struct ThemeTests {
    static let pairs: [ContrastPair] = {
        let palette = Palette.standard
        let grounds = [
            Ground(name: "background", swatch: palette.background, fill: nil),
            Ground(name: "surface", swatch: palette.surface, fill: nil),
            Ground(name: "surfaceSecondary", swatch: palette.surfaceSecondary, fill: nil),
            Ground(name: "userBubble", swatch: palette.userBubble, fill: nil),
            Ground(name: "menu", swatch: palette.menu, fill: nil),
            Ground(name: "selected row", swatch: palette.background, fill: palette.fill),
            Ground(name: "open chip", swatch: palette.surface, fill: palette.fill),
            Ground(name: "group block", swatch: palette.background, fill: palette.groupFill),
            Ground(name: "shown group block", swatch: palette.background, fill: palette.groupShownFill),
        ]
        var pairs: [ContrastPair] = []
        for (textName, text) in [("textPrimary", palette.textPrimary), ("textSecondary", palette.textSecondary)] {
            for ground in grounds {
                pairs.append(
                    ContrastPair(
                        name: "\(textName) on \(ground.name)", text: text, background: ground.swatch, fill: ground.fill)
                )
            }
        }
        for (textName, text) in [
            ("addition", palette.addition), ("removal", palette.removal), ("accentText", palette.accentText),
            ("mergedText", palette.mergedText),
        ] {
            for ground in grounds.prefix(3) + [grounds[5], grounds[8]] {
                pairs.append(
                    ContrastPair(
                        name: "\(textName) on \(ground.name)", text: text, background: ground.swatch, fill: ground.fill)
                )
            }
        }
        for (lineName, line) in [
            ("added line", palette.additionBackground), ("removed line", palette.removalBackground),
        ] {
            for (textName, text) in [("textPrimary", palette.textPrimary), ("textSecondary", palette.textSecondary)] {
                pairs.append(
                    ContrastPair(
                        name: "\(textName) on \(lineName)", text: text, background: palette.surfaceWell, fill: line))
            }
        }
        for (kind, color) in [
            ("syntaxKeyword", palette.syntaxKeyword), ("syntaxString", palette.syntaxString),
            ("syntaxNumber", palette.syntaxNumber), ("syntaxComment", palette.syntaxComment),
            ("syntaxType", palette.syntaxType), ("syntaxFunction", palette.syntaxFunction),
            ("syntaxProperty", palette.syntaxProperty), ("syntaxMeta", palette.syntaxMeta),
        ] {
            pairs.append(
                ContrastPair(name: "\(kind) on surfaceWell", text: color, background: palette.surfaceWell, fill: nil))
        }
        pairs += [
            // A selected segment holds primary icons and names only.
            ContrastPair(
                name: "textPrimary on segmentSelected", text: palette.textPrimary, background: palette.segmentSelected,
                fill: nil),
            // A filled button on a card, under the pointer: its icon turns primary.
            ContrastPair(
                name: "textPrimary on strongFill", text: palette.textPrimary, background: palette.surface,
                fill: palette.strongFill),
            ContrastPair(
                name: "attentionText on surface", text: palette.attentionText, background: palette.surface, fill: nil),
            ContrastPair(
                name: "onAccent on accentFill", text: palette.onAccent, background: palette.accentFill, fill: nil),
            ContrastPair(
                name: "onAccent on dangerFill", text: palette.onAccent, background: palette.dangerFill, fill: nil),
            ContrastPair(
                name: "inverse on textPrimary", text: palette.surface, background: palette.textPrimary, fill: nil),
            // A grey button of a card, and the well of a command, on the group of the card.
            ContrastPair(
                name: "textPrimary on a button of a card", text: palette.textPrimary,
                background: palette.surfaceSecondary, fill: palette.fill),
            // The filled buttons and the grey cards under the pointer.
            ContrastPair(
                name: "inverse on textPrimaryHover", text: palette.surface, background: palette.textPrimaryHover,
                fill: nil),
            ContrastPair(
                name: "onAccent on accentFillHover", text: palette.onAccent, background: palette.accentFillHover,
                fill: nil),
            ContrastPair(
                name: "onAccent on dangerFillHover", text: palette.onAccent, background: palette.dangerFillHover,
                fill: nil),
        ]
        for (textName, text) in [
            ("textPrimary", palette.textPrimary), ("textSecondary", palette.textSecondary),
            ("removal", palette.removal),
        ] {
            pairs.append(
                ContrastPair(
                    name: "\(textName) on surfaceSecondaryHover", text: text,
                    background: palette.surfaceSecondaryHover, fill: nil))
        }
        return pairs
    }()

    @Test(arguments: pairs, [false, true])
    func textsAreReadable(pair: ContrastPair, dark: Bool) {
        let contrast = pair.contrast(dark: dark)
        #expect(contrast >= 4.5, "\(pair.name) \(dark ? "dark" : "light"): \(contrast)")
    }

    /// The icons laid on a fill alone, the round buttons of a swipe, reach the contrast of a
    /// graphic: 3 to 1.
    @Test(arguments: [false, true])
    func iconsOnTheirFillsAreSeen(dark: Bool) {
        let palette = Palette.standard
        for fill in [palette.actionNeutral, palette.danger] {
            let pair = ContrastPair(name: "onAccent icon", text: palette.onAccent, background: fill, fill: nil)
            #expect(pair.contrast(dark: dark) >= 3, "\(dark ? "dark" : "light"): \(pair.contrast(dark: dark))")
        }
    }

    /// A filled button reads as a button on the background and on a card alike, and looks the same
    /// on both: its opaque fill is the light fill as it shows on the background, and it stands out
    /// of what it lies on, at rest and under the pointer.
    @Test(arguments: [false, true])
    func filledButtonsLookTheSameOnTheBackgroundAndOnACard(dark: Bool) {
        let palette = Palette.standard
        func color(_ swatch: Swatch) -> RGBA { dark ? swatch.dark : swatch.light }
        let mode = dark ? "dark" : "light"
        let expected = color(palette.fill).composited(over: color(palette.background))
        let solid = color(palette.solidFill)
        #expect(solid.opacity == 1)
        for (got, want) in [(solid.red, expected.red), (solid.green, expected.green), (solid.blue, expected.blue)] {
            #expect(abs(got - want) <= 1.0 / 255, "solidFill \(mode): \(got) for \(want)")
        }
        for (name, surface) in [("background", palette.background), ("card", palette.surface)] {
            let rest = solid.contrast(with: color(surface))
            #expect(rest >= 1.1, "solidFill on the \(name), \(mode): \(rest)")
        }
        let hoveredOnCard = color(palette.strongFill)
        #expect(hoveredOnCard.opacity == 1)
        #expect(hoveredOnCard.contrast(with: color(palette.surface)) >= 1.2, "strongFill on the card, \(mode)")
        #expect(hoveredOnCard.contrast(with: solid) >= 1.2, "strongFill against solidFill, \(mode)")
        let hoveredOnBackground = color(palette.segmentSelected).contrast(with: color(palette.background))
        #expect(hoveredOnBackground >= 1.05, "segmentSelected on the background, \(mode)")
    }

    /// Every filled button is seen to change under the pointer, in both appearances: the strong ones by a
    /// clear step, the grey one by a smaller step, since the grey text of a card stays readable on it.
    @Test(arguments: [false, true])
    func filledButtonsAreSeenToAnswerThePointer(dark: Bool) {
        let palette = Palette.standard
        func color(_ swatch: Swatch) -> RGBA { dark ? swatch.dark : swatch.light }
        for (name, rest, hovered, step) in [
            ("textPrimary", palette.textPrimary, palette.textPrimaryHover, 1.2),
            ("accentFill", palette.accentFill, palette.accentFillHover, 1.2),
            ("dangerFill", palette.dangerFill, palette.dangerFillHover, 1.2),
            ("surfaceSecondary", palette.surfaceSecondary, palette.surfaceSecondaryHover, 1.1),
            ("surface", palette.surface, palette.surfaceSecondaryHover, 1.1),
        ] {
            let seen = color(hovered).contrast(with: color(rest))
            #expect(seen >= step, "\(name) \(dark ? "dark" : "light"): \(seen) for \(step)")
        }
    }

    /// The grey group of a card, drawn by AppKit, is the theme's secondary surface, in each
    /// appearance.
    @Test(arguments: [false, true])
    func aDrawnColorResolvesPerAppearance(dark: Bool) throws {
        let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
        var resolved: CGColor?
        appearance.performAsCurrentDrawingAppearance { resolved = NativeColor.surfaceSecondary.nsColor.cgColor }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let components = try #require(
            resolved?.converted(to: space, intent: .defaultIntent, options: nil)?.components)
        let swatch = Palette.standard.surfaceSecondary
        let want = dark ? swatch.dark : swatch.light
        #expect(components.count == 4)
        for (got, expected) in zip(components, [want.red, want.green, want.blue, want.opacity]) {
            #expect(abs(Double(got) - expected) <= 1.0 / 255, "\(dark ? "dark" : "light"): \(got) for \(expected)")
        }
    }

    @Test func componentsAreReadFromTheHexValue() {
        let color = RGBA(rgb: 0xFF8000, opacity: 0.5)
        #expect(color.red == 1)
        #expect(abs(color.green - 128.0 / 255) < 0.0001)
        #expect(color.blue == 0)
        #expect(color.opacity == 0.5)
    }

    @Test func blackOnWhiteHasTheHighestContrast() {
        let contrast = RGBA(rgb: 0x000000).contrast(with: RGBA(rgb: 0xFFFFFF))
        #expect(abs(contrast - 21) < 0.01)
        #expect(RGBA(rgb: 0x0A84FF).contrast(with: RGBA(rgb: 0x0A84FF)) == 1)
    }

    @Test func aTranslucentColorMixesWithWhatIsBelow() {
        let half = RGBA(rgb: 0x000000, opacity: 0.5).composited(over: RGBA(rgb: 0xFFFFFF))
        #expect(abs(half.red - 0.5) < 0.0001)
        #expect(half.opacity == 1)
    }
}
