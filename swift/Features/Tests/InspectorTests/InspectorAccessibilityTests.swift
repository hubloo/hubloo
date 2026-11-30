import Testing

@testable import Inspector

@Suite struct InspectorAccessibilityTests {
    @Test func theArrowOfTheBranchIsReadAsCommitsToPush() {
        #expect(GitBlock.aheadLabel(1) == "1 commit à pousser")
        #expect(GitBlock.aheadLabel(3) == "3 commits à pousser")
    }
}
