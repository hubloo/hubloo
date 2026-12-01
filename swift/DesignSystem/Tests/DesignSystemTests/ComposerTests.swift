import Foundation
import Testing

@testable import DesignSystem

@Suite struct ComposerTests {
    @Test func aChipShowsItsSelectedEntryOrWhatItsOwnerKnows() {
        #expect(ChipLabel.selected.text(selected: "Opus 5.5") == "Opus 5.5")
        #expect(ChipLabel.selected.text(selected: nil) == nil)
        #expect(ChipLabel.known("Opus 5.5 · 1M").text(selected: "Claude Code config") == "Opus 5.5 · 1M")
        #expect(ChipLabel.known(nil).text(selected: "Claude Code config") == nil, "a placeholder while unknown")
        #expect(ChipLabel.tentative("Opus 5.5").text(selected: nil) == "Opus 5.5")
        #expect(ChipLabel.tentative("Opus 5.5").isTentative, "drawn in grey: it may no longer hold")
        #expect(!ChipLabel.known("Opus 5.5").isTentative)
        #expect(ChipLabel.known(nil).spoken(nil) == "not known yet")
        #expect(ChipLabel.known("Opus 5.5").spoken("Opus 5.5") == "Opus 5.5")
        #expect(ChipLabel.tentative("Opus 5.5").spoken("Opus 5.5") == "Opus 5.5, not confirmed")
    }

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
        #expect(ActivityDetail.received(684).label(in: Locale(identifier: "en")) == "↓ 684 tokens")
        #expect(ActivityDetail.sent(41_000).label(in: Locale(identifier: "en")) == "↑ 41k tokens")
        #expect(ActivityDetail.sent(41_000).label(in: Locale(identifier: "fr")) == "↑ 41\u{202F}k tokens")
        #expect(ActivityDetail.text("npm test").label == "npm test")
    }

    @Test func returnAnswersOnlyThePrimaryAnswer() {
        #expect(DockAction(id: "a", title: "A", isPrimary: true, key: .return) {}.boundKey == .return)
        #expect(DockAction(id: "a", title: "A", key: .return) {}.boundKey == nil)
        #expect(DockAction(id: "r", title: "R", key: .escape) {}.boundKey == .escape)
        #expect(DockAction(id: "t", title: "T") {}.boundKey == nil)
    }

    @Test func theActivityLineCountsSecondsThenMinutes() {
        #expect(ActivityLine.timing(elapsed: 4, detail: nil) == "4 s")
        #expect(ActivityLine.timing(elapsed: 59, detail: nil) == "59 s")
        #expect(ActivityLine.timing(elapsed: 60, detail: nil) == "1 min")
        #expect(
            ActivityLine.timing(elapsed: 65, detail: .received(684), locale: Locale(identifier: "en"))
                == "1 min 05 s · ↓ 684 tokens")
        #expect(ActivityLine.timing(elapsed: 725, detail: nil) == "12 min")
    }
}
