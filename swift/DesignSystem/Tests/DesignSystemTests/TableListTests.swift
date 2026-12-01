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
    @Test func aFullSwipeNeverRunsADestructiveAction() {
        let actions = [
            TableListAction(id: "delete", title: "Supprimer", symbol: .trash, tint: .clear, isDestructive: true) {},
            TableListAction(id: "read", title: "Lu", symbol: .markRead, tint: .clear) {},
            TableListAction(id: "archive", title: "Archiver", symbol: .archive, tint: .clear) {},
        ]
        #expect(TableListAction.swipeOrder(actions).map(\.id) == ["read", "archive", "delete"])
    }
}

@Suite struct SessionLineCountTests {
    @Test func theFolderOfASessionOutsideAProjectTakesTheFirstLine() {
        let inFolder = SessionSummary(id: "1", folder: "finder-kit", title: "Map the kit", age: "2m")
        #expect(inFolder.place() == "finder-kit")
        #expect(inFolder.lineCount() == 2)
        #expect(inFolder.lineCount(showsProject: false) == 1)
        let inProject = SessionSummary(id: "2", project: "api", folder: "api", title: "Auth", age: "2m")
        #expect(inProject.place() == "api")
        #expect(SessionSummary(id: "3", title: "Check the disk", age: "5h").lineCount() == 1)
    }
}

#if os(macOS)
    /// The rows of one shape must share one height, the list measuring only the first of them.
    @MainActor @Suite struct BlockShapeTests {
        private func height(_ view: some View) -> CGFloat {
            NSHostingView(rootView: view.frame(width: Size.sidebar)).fittingSize.height
        }

        @Test func sessionsOfOneLineCountAreAsTall() {
            let sessions = [
                SessionSummary(id: "1", title: "Court", age: "2m"),
                SessionSummary(id: "2", project: "api", title: "Titre", age: "2m"),
                SessionSummary(id: "3", project: "api", title: "Titre", branch: "feat/x", age: "1h", status: .done),
                SessionSummary(
                    id: "4", project: "api", title: "Titre", branch: "feat/x", age: "1h", status: .unread,
                    pullRequest: .open, added: 3),
                SessionSummary(id: "5", title: "Titre", age: "3j", status: .failed, added: 1, removed: 2),
                SessionSummary(id: "6", folder: "finder-kit", title: "Titre", age: "2m"),
                SessionSummary(id: "7", folder: "finder-kit", title: "Titre", age: "2m", status: .done, added: 3),
            ]
            var heights: [Int: Set<CGFloat>] = [:]
            for session in sessions {
                for showsProject in [true, false] {
                    let lines = session.lineCount(showsProject: showsProject)
                    heights[lines, default: []].insert(height(SessionBlock(session, showsProject: showsProject)))
                }
            }
            #expect(heights.values.allSatisfy { $0.count == 1 })
            #expect(Set(heights.values.compactMap(\.first)).count == heights.count, "each count its own height")
        }

        @Test func projectsOfOneLineCountAreAsTall() {
            let projects = [
                ProjectSummary(id: "1", name: "api", age: "2m"),
                ProjectSummary(id: "2", name: "api", branch: "main", age: "2m", sessionCount: 2),
                ProjectSummary(id: "3", name: "api", branch: "main", age: "2m", status: .done, sessionCount: 2),
            ]
            var heights: [Int: Set<CGFloat>] = [:]
            for project in projects {
                heights[project.lineCount, default: []].insert(height(ProjectBlock(project)))
            }
            #expect(heights.values.allSatisfy { $0.count == 1 })
        }
    }
#endif
