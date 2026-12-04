import CoreGraphics
import Testing

@testable import DesignSystem

/// The two columns of a block of the sidebar: where each starts, and what a leading line leaves on
/// its right.
@Suite struct SidebarColumnsTests {
    @Test func centresTheShorterColumn() {
        let offsets = SidebarColumns.offsets(leadingCount: 3, trailingCount: 2)
        #expect(offsets.leading == 0)
        #expect(offsets.trailing == 0.5)
    }

    @Test func centresTheLeadingColumnWhenItIsTheShorter() {
        // A session inside its folder, whose line is hidden: title and branch beside age, status and counts.
        let offsets = SidebarColumns.offsets(leadingCount: 2, trailingCount: 3)
        #expect(offsets.leading == 0.5)
        #expect(offsets.trailing == 0)
    }

    @Test func aLineGivesWayOnlyToTheTrailingLineBesideIt() {
        // Folder, title, branch beside age, status, the pull request and its counts.
        let reserved = SidebarColumns.reservedWidths(leadingCount: 3, trailingWidths: [20, 12, 70])
        #expect(reserved == [20, 12, 70])
    }

    @Test func aLineGivesWayToBothTrailingLinesItStraddles() {
        // A folder without branch: its name and remote straddle the age, the state and the counts.
        let reserved = SidebarColumns.reservedWidths(leadingCount: 2, trailingWidths: [20, 12, 40])
        #expect(reserved == [20, 40])
    }

    @Test func aLineAboveOrBelowTheTrailingColumnTakesTheWholeWidth() {
        let reserved = SidebarColumns.reservedWidths(leadingCount: 3, trailingWidths: [20])
        #expect(reserved == [0, 20, 0])
    }

    @Test func offersALeadingLineWhatItsLineLeaves() {
        let widths = SidebarColumns.leadingWidths(
            blockWidth: 200, leadingCount: 3, trailingWidths: [20, 12, 70], spacing: 8)
        #expect(widths == [172, 180, 122])
    }

    @Test func offersNothingInABlockNarrowerThanItsRightColumn() {
        let widths = SidebarColumns.leadingWidths(
            blockWidth: 50, leadingCount: 3, trailingWidths: [60], spacing: 8)
        #expect(widths == [50, 0, 50])
    }

    @Test func isAsTallAsItsLongerColumn() {
        let size = SidebarColumns.size(
            proposedWidth: nil, leadingWidths: [40, 90], trailingWidths: [20, 12, 30], spacing: 8, lineHeight: 17)
        // Three lines high, the widest lines of both columns side by side.
        #expect(size == CGSize(width: 128, height: 51))
    }

    @Test func takesTheWidthOffered() {
        let size = SidebarColumns.size(
            proposedWidth: 220, leadingWidths: [40], trailingWidths: [20], spacing: 8, lineHeight: 17)
        #expect(size == CGSize(width: 220, height: 17))
    }
}
