import Testing

@testable import DesignSystem

@Suite struct TypographyTests {
    @Test func thereAreSixStyles() {
        #expect(TextStyle.allCases.count == 6)
    }

    @Test func theTitleIsTheLargest() {
        let largest = TextStyle.allCases.max { $0.size < $1.size }
        #expect(largest == .title)
    }

    @Test func theSectionTitleStandsAStepUnderTheTitleAndClearlyOverTheText() {
        #expect(TextStyle.sectionTitle.size < TextStyle.title.size)
        #expect(TextStyle.sectionTitle.size >= TextStyle.text.size + 4)
        #expect(TextStyle.sectionTitle.size == 17)
        #expect(TextStyle.sectionTitle.weight == .semibold)
    }

    @Test func theSidebarTextStaysSmall() {
        for style in TextStyle.allCases where style != .title && style != .sectionTitle {
            #expect(style.size <= 13)
        }
    }
}

@Suite struct ReadingSizeTests {
    @Test func theReadingSizeScalesEveryRole() {
        for role in [ReadingRole.text, .code, .heading(1), .heading(3)] {
            #expect(role.size(at: .small) < role.size(at: .medium))
            #expect(role.size(at: .medium) < role.size(at: .large))
        }
        #expect(ReadingRole.text.size(at: .medium) == TextStyle.text.size)
        #expect(ReadingRole.code.size(at: .medium) == TextStyle.mono.size)
    }

    @Test func headingsShrinkByLevelDownToTheText() {
        let sizes = (1...6).map { ReadingRole.heading($0).size(at: .medium) }
        #expect(sizes == sizes.sorted(by: >))
        #expect(sizes.last == ReadingRole.text.size(at: .medium))
    }
}
