import DesignSystem
import Kit
import Testing

@testable import Chat

/// How a long block of tool lines folds: which lines show, and what the line that ends it says.
@Suite struct ToolFoldTests {
    /// A block of count commands, the one at running still running, the one at failed failed.
    private func block(_ count: Int, running: Int? = nil, failed: Int? = nil) -> [ToolEntry] {
        (0..<count).map { index in
            var call = Hubloo_V1_ToolCall()
            call.name = "Bash"
            call.inputJson = #"{"command":"step \#(index)"}"#
            call.status = index == running ? .running : index == failed ? .failed : .succeeded
            return ToolEntry(id: "e\(index)", calls: [call])
        }
    }

    @Test func fourToolLinesShowWhole() {
        #expect(ToolPresentation.fold(for: block(4), unfolded: false) == nil)
        #expect(ToolPresentation.shown(block(4), unfolded: false).count == 4)
    }

    @Test func fiveToolLinesFoldAfterTheirFirstThree() {
        let entries = block(5)
        #expect(ToolPresentation.shown(entries, unfolded: false).map(\.id) == ["e0", "e1", "e2"])
        #expect(
            ToolPresentation.fold(for: entries, unfolded: false) == ToolFold(label: "2 more actions", isUnfolded: false)
        )
    }

    @Test func aFoldNamesTheActionRunningAmongThoseFoldedAway() {
        #expect(
            ToolPresentation.fold(for: block(8, running: 6, failed: 4), unfolded: false)
                == ToolFold(label: "5 more actions", isUnfolded: false, subject: "step 6", mono: true, result: .running)
        )
    }

    @Test func aFoldShowsAFailureFoldedAwayAlone() {
        #expect(ToolPresentation.fold(for: block(6, failed: 5), unfolded: false)?.result == .failed)
        // A failure among the lines shown shows on its own line already.
        #expect(ToolPresentation.fold(for: block(6, failed: 1), unfolded: false)?.result == nil)
    }

    @Test func aFoldNamesASkillRunningWithItsVerb() {
        var entries = block(5)
        var skill = Hubloo_V1_ToolCall()
        skill.name = "Skill"
        skill.inputJson = #"{"skill":"review"}"#
        skill.status = .running
        entries[4] = ToolEntry(id: "e4", calls: [skill])
        #expect(ToolPresentation.fold(for: entries, unfolded: false)?.subject == "Skill review")
    }

    @Test func aBlockUnfoldsOnItsOwnWhileALineItWouldFoldAwayIsOpen() {
        #expect(ToolPresentation.unfoldsByDefault(block(5), open: ["e3"]))
        #expect(!ToolPresentation.unfoldsByDefault(block(5), open: ["e2"]))
        // Four lines show whole: nothing folds away to keep open.
        #expect(!ToolPresentation.unfoldsByDefault(block(4), open: ["e3"]))
    }

    @Test func anUnfoldedBlockShowsEveryLineThenOffersToFoldBack() {
        let entries = block(7, running: 6)
        #expect(ToolPresentation.shown(entries, unfolded: true).count == 7)
        #expect(ToolPresentation.fold(for: entries, unfolded: true) == ToolFold(label: "Show less", isUnfolded: true))
    }
}
