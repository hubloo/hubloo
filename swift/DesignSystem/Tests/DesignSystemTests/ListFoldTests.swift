import Testing

@testable import DesignSystem

@Suite struct ListFoldTests {
    @Test func aShortListShowsEverythingWithoutFooter() {
        let fold = ListFold(count: 5, limit: 5, isExpanded: false)
        #expect(fold == ListFold(count: 5, limit: 5, isExpanded: true))
        #expect(fold.visibleCount == 5)
        #expect(fold.hiddenCount == 0)
        #expect(!fold.isFoldable)
    }

    @Test func aLongListFoldsBehindItsLimit() {
        let fold = ListFold(count: 12, limit: 3, isExpanded: false)
        #expect(fold.visibleCount == 3)
        #expect(fold.hiddenCount == 9)
        #expect(fold.isFoldable)
    }

    @Test func aListNeverShowsMoreThanItsLimitFolded() {
        let fold = ListFold(count: 6, limit: 5, isExpanded: false)
        #expect(fold.visibleCount == 5)
        #expect(fold.hiddenCount == 1)
    }

    @Test func anExpandedListShowsEverythingAndKeepsItsFooter() {
        let fold = ListFold(count: 12, limit: 3, isExpanded: true)
        #expect(fold.visibleCount == 12)
        #expect(fold.hiddenCount == 0)
        #expect(fold.isFoldable)
    }

    @Test func negativeValuesCountAsZero() {
        let fold = ListFold(count: -2, limit: -1, isExpanded: false)
        #expect(fold.visibleCount == 0)
        #expect(fold.hiddenCount == 0)
    }

    @Test func theFooterSaysWhatTheListAsks() {
        #expect(FoldLabel.count.title(hiddenCount: 9, isExpanded: false) == "9 de plus")
        #expect(FoldLabel.more.title(hiddenCount: 9, isExpanded: false) == "voir plus")
        #expect(FoldLabel.count.title(hiddenCount: 0, isExpanded: true) == "Réduire")
    }

    @Test func theFooterSaysTheTextItIsGivenUntilUnfolded() {
        #expect(FoldLabel.text("3 de plus").title(hiddenCount: 9, isExpanded: false) == "3 de plus")
        #expect(FoldLabel.text("voir les checks").title(hiddenCount: 1, isExpanded: true) == "Réduire")
    }
}

@MainActor @Suite struct ProgressRowTests {
    @Test func showsTheValueItIsGiven() {
        #expect(ProgressRow("Tâches", fraction: 0.3, value: "3/10").valueText == "3/10")
    }

    @Test func writesThePercentageWithoutValue() {
        #expect(ProgressRow("Semaine", fraction: 0.38).valueText == Format.percent(0.38))
    }
}
