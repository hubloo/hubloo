import Testing

@testable import DesignSystem

@Suite struct TypographyTests {
    @Test func thereAreFiveStyles() {
        #expect(TextStyle.allCases.count == 5)
    }

    @Test func theTitleIsTheLargest() {
        let largest = TextStyle.allCases.max { $0.size < $1.size }
        #expect(largest == .title)
    }

    @Test func theSidebarTextStaysSmall() {
        for style in TextStyle.allCases where style != .title {
            #expect(style.size <= 13)
        }
    }
}
