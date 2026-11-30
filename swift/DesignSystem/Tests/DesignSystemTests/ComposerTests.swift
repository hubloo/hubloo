import Testing

@testable import DesignSystem

@Suite struct ComposerTests {
    @Test func aMenuHasAPrimaryHeadingPerSectionAndAGreyOnePerGroup() {
        let options = [
            MenuOption("a1", title: "A 1", section: "One", group: "A"),
            MenuOption("a2", title: "A 2", section: "One", group: "A"),
            MenuOption("b1", title: "B 1", section: "One", group: "B"),
            MenuOption("c1", title: "C 1", section: "Two", group: "A"),
        ]
        let sections = MenuSection.sections(of: options)
        #expect(sections.map(\.title) == ["One", "A", "B", "Two", "A"])
        #expect(sections.map(\.level) == [.primary, .secondary, .secondary, .primary, .secondary])
        #expect(sections.map { $0.options.map(\.id) } == [[], ["a1", "a2"], ["b1"], [], ["c1"]])
        #expect(Set(sections.map(\.id)).count == sections.count)
    }

    @Test func aPlainMenuIsOneRunWithoutHeading() {
        let sections = MenuSection.sections(of: ["Low", "High"].map { MenuOption($0, title: $0) })
        #expect(sections.count == 1)
        #expect(sections[0].title == nil)
        #expect(sections[0].options.count == 2)
    }

    @Test func activityDetailsAreWrittenWithTheirArrow() {
        #expect(ActivityDetail.received(684).label == "↓ 684 tokens")
        #expect(ActivityDetail.sent(41_000).label == "↑ 41\u{202F}k tokens")
        #expect(ActivityDetail.text("npm test").label == "npm test")
    }

    @Test func returnAnswersOnlyThePrimaryAnswer() {
        #expect(DockAction(id: "a", title: "A", isPrimary: true, key: .return) {}.boundKey == .return)
        #expect(DockAction(id: "a", title: "A", key: .return) {}.boundKey == nil)
        #expect(DockAction(id: "r", title: "R", key: .escape) {}.boundKey == .escape)
        #expect(DockAction(id: "t", title: "T") {}.boundKey == nil)
    }

    @Test func theActivityLineCountsWholeMinutes() {
        #expect(ActivityLine.timing(elapsed: 59, detail: nil) == "<\u{202F}1 min")
        #expect(ActivityLine.timing(elapsed: 60, detail: nil) == "1 min")
        #expect(ActivityLine.timing(elapsed: 179, detail: .received(684)) == "2 min · ↓ 684 tokens")
    }
}
