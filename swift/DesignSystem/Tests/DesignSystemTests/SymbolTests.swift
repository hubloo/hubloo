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
            #expect(Symbol(rawValue: "rectangle.stack") == .card)
        }
    }
#endif
