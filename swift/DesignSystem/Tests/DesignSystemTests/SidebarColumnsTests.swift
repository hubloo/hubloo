import CoreGraphics
import Testing

@testable import DesignSystem

/// The two columns of a block of the sidebar: where each starts, and what a leading line leaves on
/// its right.
@Suite struct SidebarColumnsTests {
    @Test func centresTheShorterColumn() {
        let offsets = SidebarColumns.offsets(leadingCount: 3, trailingCount: 2, alignsTop: false)
        #expect(offsets.leading == 0)
        #expect(offsets.trailing == 0.5)
    }

    @Test func startsBothColumnsAtTheTopWhenTold() {
        let offsets = SidebarColumns.offsets(leadingCount: 2, trailingCount: 3, alignsTop: true)
        #expect(offsets.leading == 0)
        #expect(offsets.trailing == 0)
    }

    @Test func aLineGivesWayOnlyToTheTrailingLineBesideIt() {
        // Project, title, branch beside age, status, the pull request and its counts.
        let reserved = SidebarColumns.reservedWidths(leadingCount: 3, trailingWidths: [20, 12, 70], alignsTop: false)
        #expect(reserved == [20, 12, 70])
    }

    @Test func aLineGivesWayToBothTrailingLinesItStraddles() {
        // A project without branch: its name and remote straddle the age, the state and the counts.
        let reserved = SidebarColumns.reservedWidths(leadingCount: 2, trailingWidths: [20, 12, 40], alignsTop: false)
        #expect(reserved == [20, 40])
    }

    @Test func aLineBelowTheTrailingColumnTakesTheWholeWidth() {
        let reserved = SidebarColumns.reservedWidths(leadingCount: 3, trailingWidths: [20], alignsTop: true)
        #expect(reserved == [20, 0, 0])
    }
}
