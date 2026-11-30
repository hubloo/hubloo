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
    }
#endif
