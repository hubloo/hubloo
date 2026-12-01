import Testing

@testable import ModuleViews

@Suite struct ModuleAccessibilityTests {
    @Test func theArrowOfTheBranchIsReadAsCommitsToPush() {
        #expect(ModuleRow.spoken("↑3") == "3 commits to push")
    }

    @Test func anyOtherValueIsReadAsItIsWritten() {
        #expect(ModuleRow.spoken("#142") == "#142")
        #expect(ModuleRow.spoken("↑") == "↑")
    }
}
