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
