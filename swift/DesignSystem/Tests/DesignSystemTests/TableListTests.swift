import Foundation
import SwiftUI
import Testing

@testable import DesignSystem

#if os(macOS)
    import AppKit
#endif

private func items(_ ids: [String], shapes: [String: Int] = [:]) -> [TableListItem<String>] {
    ids.map { TableListItem(id: $0, shape: shapes[$0] ?? 0) }
}

@Suite struct TableListUpdateTests {
    @Test func changesNothingForTheSameRows() {
        #expect(TableListUpdate.between(items(["a", "b"]), items(["a", "b"])) == .none)
    }

    @Test func removesAndInsertsTheRowsThatCameAndWent() {
        let update = TableListUpdate.between(items(["a", "b", "c"]), items(["x", "a", "c", "y"]))
        #expect(update == .steps(removed: [1], inserted: [0, 3], reshaped: []))
    }

    @Test func followsARowThatChangedItsShape() {
        let update = TableListUpdate.between(items(["a", "b"]), items(["a", "b"], shapes: ["b": 2]))
        #expect(update == .steps(removed: [], inserted: [], reshaped: [1]))
    }

    @Test func movesOneRowUpOrDown() {
        #expect(
            TableListUpdate.between(items(["a", "b", "c", "d"]), items(["c", "a", "b", "d"]))
                == .move(source: 2, destination: 0, reshaped: []))
        #expect(
            TableListUpdate.between(items(["a", "b", "c", "d"]), items(["b", "c", "a", "d"]))
                == .move(source: 0, destination: 2, reshaped: []))
        #expect(
            TableListUpdate.between(items(["a", "b", "c"]), items(["c", "a", "b"], shapes: ["c": 1]))
                == .move(source: 2, destination: 0, reshaped: [0]))
        #expect(
            TableListUpdate.between(items(["a", "b", "c"]), items(["b", "c", "a"], shapes: ["c": 1, "a": 2]))
                == .move(source: 0, destination: 2, reshaped: [1, 2]))
    }

    @Test func reloadsWhatItCannotFollow() {
        #expect(TableListUpdate.between(items(["a", "b", "c", "d"]), items(["b", "a", "d", "c"])) == .reload)
        #expect(TableListUpdate.between(items(["a", "b", "c"]), items(["c", "x", "a"])) == .reload)
        #expect(TableListUpdate.between(items(["a"]), items(["b", "b"])) == .reload)
        let many = (0..<500).map { "row\($0)" }
        #expect(TableListUpdate.between(items([]), items(many)) == .reload)
    }
}

@MainActor @Suite struct TableListActionTests {
    private let actions = [
        TableListAction(id: "delete", title: "Delete", symbol: .trash, tint: .clear, isDestructive: true) {},
        TableListAction(id: "read", title: "Mark as read", symbol: .markRead, tint: .clear) {},
        TableListAction(id: "archive", title: "Archive", symbol: .archive, tint: .clear) {},
    ]

    @Test func aDestructiveActionIsNeverAgainstTheEdge() {
        #expect(TableListAction.swipeOrder(actions).map(\.id) == ["read", "archive", "delete"])
        // The strip lays them out from its leading side: the one against the edge comes last.
        #expect(SwipeLayout.stripOrder(actions).map(\.id) == ["delete", "archive", "read"])
        #expect(SwipeLayout.stripOrder(actions).last?.isDestructive == false)
    }

    @Test func theStripHoldsRoundButtonsSideBySide() {
        #expect(SwipeLayout.width(count: 0) == 0)
        #expect(
            SwipeLayout.width(count: 3)
                == 3 * Size.swipeAction + 2 * SwipeLayout.spacing + 2 * SwipeLayout.padding)
    }

    @Test func aSwipeOpensPastHalfOfTheStripAndNeverRunsAnAction() {
        let width = SwipeLayout.width(count: 3)
        #expect(SwipeLayout.offset(from: 0, by: 20, width: width) == 0, "the row never moves toward the trailing edge")
        #expect(SwipeLayout.offset(from: 0, by: -10_000, width: width) == -width * 1.25)
        #expect(SwipeLayout.offset(from: -width, by: 30, width: width) == -width + 30)
        #expect(SwipeLayout.isOpen(at: -width * 0.6, width: width))
        #expect(!SwipeLayout.isOpen(at: -width * 0.4, width: width))
        #expect(!SwipeLayout.isOpen(at: -10, width: 0))
    }
}

@Suite struct SessionLineCountTests {
    @Test func theFolderOfASessionTakesTheFirstLine() {
        let inFolder = SessionSummary(id: "1", folder: "finder-kit", title: "Map the kit", age: "2m")
        #expect(inFolder.place() == MetaLine(.folder, "finder-kit"))
        #expect(inFolder.lineCount() == 2)
        #expect(inFolder.lineCount(showsFolder: false) == 1)
        #expect(SessionSummary(id: "3", title: "Check the disk", age: "5h").lineCount() == 1)
    }

    @Test func theTaskOfAChatStandsWhereTheFolderDoes() {
        let chat = SessionSummary(id: "1", folder: "api", task: "Share a ride › Dev", title: "Routes", age: "2m")
        #expect(chat.place() == MetaLine(.checklist, "Share a ride › Dev"))
        #expect(chat.place(showsFolder: false) == chat.place(), "the list of a folder names no task above it")
        #expect(chat.lineCount(showsFolder: false) == 2)
    }
}

#if os(macOS)
    @MainActor @Suite struct SwipeStripLayoutTests {
        private let actions = [
            TableListAction(id: "read", title: "Mark as read", symbol: .markRead, tint: .gray) {},
            TableListAction(id: "archive", title: "Archive", symbol: .archive, tint: .gray) {},
            TableListAction(id: "delete", title: "Delete", symbol: .trash, tint: .red, isDestructive: true) {},
        ]

        @Test func theStripIsAsWideAsItsLayoutSays() {
            let strip = NSHostingView(rootView: SwipeActionStrip(actions: actions) {})
            #expect(strip.fittingSize.width == SwipeLayout.width(count: actions.count))
            #expect(strip.fittingSize.height >= Size.swipeAction)
        }

        @Test func theRowMovesItsCellAndLaysTheStripAtItsTrailingEdge() {
            let row = TableListRowView(frame: CGRect(x: 0, y: 0, width: Size.sidebar, height: 51))
            let cell = NSView(frame: row.bounds)
            row.addSubview(cell)
            let width = SwipeLayout.width(count: actions.count)
            row.stripWidth = width
            row.strip = NSView()
            row.contentOffset = -width
            row.layoutSubtreeIfNeeded()

            #expect(cell.frame.minX == -width)
            #expect(row.strip?.frame == CGRect(x: Size.sidebar - width, y: 0, width: width, height: 51))
            #expect(row.subviews.first === row.strip, "the strip lies behind the cell")

            row.prepareForReuse()
            row.layoutSubtreeIfNeeded()
            #expect(row.strip == nil)
            #expect(cell.frame.minX == 0)
        }

        @Test func theCellTakesTheSizeOfItsRowAtOnceAndSlidesWithASwipe() {
            let cell = TableListCell(rootView: Color.clear)
            #expect(cell.animation(forKey: "frameSize") == nil, "a row growing never animates its cell")
            #expect(cell.animation(forKey: "frameOrigin") != nil, "a swipe slides the cell")
        }

        @Test func aPressOnARowOfAWindowInTheBackgroundLandsOnTheRow() {
            let cell = TableListCell(rootView: Color.clear)
            #expect(cell.acceptsFirstMouse(for: nil))
            #expect(!cell.acceptsFirstResponder, "a click on a row leaves the keyboard where it was")
        }
    }

    /// Lines is what the row of a GrowingList reads: how many lines it has.
    @MainActor @Observable private final class Lines {
        var count = 1
    }

    /// GrowingList is a list of one row, whose shape is how many lines it has.
    private struct GrowingList: View {
        let lines: Lines

        var body: some View {
            TableList([TableListItem(id: "a", shape: lines.count)]) { _ in GrowingRow(lines: lines) }
        }
    }

    private struct GrowingRow: View {
        let lines: Lines

        var body: some View { Color.clear.frame(height: 10 * CGFloat(lines.count)) }
    }

    @MainActor @Suite struct TableListHeightTests {
        private func table(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
        }

        @Test func aRowAloneOfItsListGrowsWithItsLines() async throws {
            let lines = Lines()
            // Off every screen, never ordered in.
            let window = NSWindow(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 200, height: 200), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: GrowingList(lines: lines))
            window.contentView = host
            func height(of count: Int) async throws -> CGFloat? {
                lines.count = count
                let expected = 10 * CGFloat(count) + 2 * Spacing.rowMargin
                for _ in 0..<100 where table(in: host)?.rect(ofRow: 0).height != expected {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(10))
                }
                return table(in: host)?.rect(ofRow: 0).height
            }
            let heights = [try await height(of: 1), try await height(of: 2), try await height(of: 3)]
            #expect(heights == [14, 24, 34], "measured as it stands now, never as it was measured before")
        }
    }
#endif

#if os(macOS)
    /// The heights of the blocks of the sidebar, which the list measures once per shape: the rows of
    /// one shape must share one height.
    @MainActor @Suite struct BlockShapeTests {
        private func height(_ view: some View) -> CGFloat {
            NSHostingView(rootView: view.frame(width: Size.sidebar)).fittingSize.height
        }

        @Test func sessionsOfOneLineCountAreAsTall() {
            let sessions = [
                SessionSummary(id: "1", title: "Court", age: "2m"),
                SessionSummary(id: "2", folder: "api", title: "Titre", age: "2m"),
                SessionSummary(id: "3", folder: "api", title: "Titre", branch: "feat/x", age: "1h", status: .done),
                SessionSummary(
                    id: "4", folder: "api", title: "Titre", branch: "feat/x", age: "1h", status: .unread,
                    pullRequest: .open, added: 3),
                SessionSummary(id: "5", title: "Titre", age: "3j", status: .failed, added: 1, removed: 2),
                SessionSummary(id: "6", folder: "finder-kit", title: "Titre", age: "2m"),
                SessionSummary(id: "7", folder: "finder-kit", title: "Titre", age: "2m", status: .done, added: 3),
            ]
            var heights: [Int: Set<CGFloat>] = [:]
            for session in sessions {
                for showsFolder in [true, false] {
                    let lines = session.lineCount(showsFolder: showsFolder)
                    heights[lines, default: []].insert(height(SessionBlock(session, showsFolder: showsFolder)))
                }
            }
            #expect(heights.values.allSatisfy { $0.count == 1 })
            #expect(Set(heights.values.compactMap(\.first)).count == heights.count, "each count its own height")
        }

        @Test func theBlocksOfAGroupStandAsFarApartAsTheRowsOfAList() {
            let session = SessionSummary(id: "1", title: "Titre", age: "2m")
            let one = height(
                GroupBlock(count: 1, isShown: false) {
                    SessionBlock(session)
                } open: {
                })
            let two = height(
                GroupBlock(count: 2, isShown: false) {
                    SessionBlock(session)
                    SessionBlock(session)
                } open: {
                })
            #expect(two - one == height(SessionBlock(session)) + 2 * Spacing.rowMargin)
        }

        @Test func foldersOfOneLineCountAreAsTall() {
            let folders = [
                FolderSummary(id: "0", name: "notes", age: "2m"),
                FolderSummary(id: "1", name: "api", isRepo: true, age: "2m"),
                FolderSummary(id: "2", name: "api", branch: "main", isRepo: true, age: "2m", sessionCount: 2),
                FolderSummary(id: "3", name: "api", branch: "main", remote: "a/api", age: "2m", status: .done),
            ]
            var heights: [Int: Set<CGFloat>] = [:]
            for folder in folders {
                heights[folder.lineCount, default: []].insert(height(FolderBlock(folder)))
            }
            #expect(heights.values.allSatisfy { $0.count == 1 })
        }
    }
#endif
