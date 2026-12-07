#if canImport(AppKit)
    import AppKit
    import Testing

    @testable import DesignSystem

    @Suite struct SymbolTests {
        // An unknown name draws nothing at all rather than failing, so a typo would go unnoticed.
        @Test(arguments: Symbol.allCases)
        func symbolExists(symbol: Symbol) {
            #expect(NSImage(systemSymbolName: symbol.rawValue, accessibilityDescription: nil) != nil)
        }

        // A box checked in a card or a list keeps its check: in one color, the check would vanish into
        // the box it is drawn on.
        @Test func aGlyphOnAFilledShapeStaysReadable() throws {
            #expect(SymbolImages.isLayered(.taskDone) && SymbolImages.isLayered(.clear))
            let plain: [Symbol] = [.checkmark, .stop, .taskPending, .taskActive, .done]
            #expect(!plain.contains(where: SymbolImages.isLayered))
            let frame = CGRect(x: 0, y: 0, width: 20, height: 20)
            let row = RowLayout(
                width: 20, height: 20,
                items: [.symbol(.taskDone, frame: frame, size: .medium, color: .success, rotation: 0)])
            let aqua = try #require(NSAppearance(named: .aqua))
            let image = try #require(RowSnapshot.image(of: row, appearance: aqua, scale: 4, background: nil))
            let pixels = try #require(Pixels(image))

            let alphas = (0..<pixels.height).flatMap { line in
                (0..<pixels.width).map { pixels.alpha(x: $0, y: line) }
            }
            let solid = alphas.filter { $0 > 240 }.count
            let lighter = alphas.filter { (40...200).contains($0) }.count
            // The check in full over its box drawn lighter; in one color the box is solid, edges aside.
            #expect(solid > 0, "the check is drawn")
            #expect(lighter > solid / 2, "the box is lighter than its check")
        }

        // A card names its symbol as the service writes it, which the app reads back into a symbol.
        @Test func theSymbolsOfTheCardsAreReadFromTheirNames() {
            #expect(Symbol(rawValue: "clock") == .clock)
            #expect(Symbol(rawValue: "shield") == .shield)
            #expect(Symbol(rawValue: "exclamationmark.triangle") == .warning)
            #expect(Symbol(rawValue: "text.rectangle") == .card)
        }

        // Each element marks its card with one of these, which the service writes by its name.
        @Test(arguments: [
            "arrow.up.forward.app", "chart.xyaxis.line", "clock", "doc.richtext", "exclamationmark.triangle", "film",
            "flag.checkered", "gauge.with.dots.needle.33percent", "list.bullet.rectangle", "map",
            "pencil.tip.crop.circle", "photo", "play.rectangle", "plusminus", "point.3.connected.trianglepath.dotted",
            "questionmark.circle", "rectangle.3.group", "shield", "square.split.2x1", "tablecells",
        ])
        func everyElementOfTheCardsHasItsSymbol(name: String) {
            #expect(Symbol(rawValue: name) != nil)
        }
    }
#endif
