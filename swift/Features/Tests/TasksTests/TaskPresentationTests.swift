import DesignSystem
import FeatureCore
import Foundation
import Kit
import SwiftProtobuf
import Testing

@testable import Tasks

private let now = Date(timeIntervalSince1970: 1_000_000)

func task(
    _ id: String, under parent: String = "", status: Hubloo_V1_TaskStatus = .todo, folders: [String] = [],
    waits: [String] = [], criteria: [Bool] = []
) -> Hubloo_V1_Task {
    .with {
        $0.id = id
        $0.title = "Title \(id)"
        $0.spaceID = "spc_1"
        $0.parentID = parent
        $0.status = status
        $0.waitsForIds = waits
        $0.folders = folders.map { name in
            .with {
                $0.name = name
                $0.path = "/work/\(name)"
            }
        }
        $0.criteria = criteria.enumerated().map { index, done in
            .with {
                $0.id = "\(id)-\(index)"
                $0.done = done
            }
        }
        $0.updateTime = Google_Protobuf_Timestamp(date: now.addingTimeInterval(-120))
    }
}

@Suite struct TaskSlideTests {
    private let tree = TaskTree([
        task("share"), task("dev", under: "share"), task("model", under: "dev"), task("alone"),
    ])

    @Test func aTaskGoesOnToThoseUnderItAndBackToThoseAbove() {
        #expect(TaskPresentation.slide(from: nil, to: "share", in: tree) == .forward)
        #expect(TaskPresentation.slide(from: "share", to: "model", in: tree) == .forward)
        #expect(TaskPresentation.slide(from: "model", to: "share", in: tree) == .backward)
        #expect(TaskPresentation.slide(from: "share", to: nil, in: tree) == .backward)
        #expect(TaskPresentation.slide(from: "dev", to: "alone", in: tree) == .forward, "elsewhere is further")
    }

    @Test func thePagesOfATaskAreUnderIt() {
        func slide(_ old: TaskNavigation.Place, _ new: TaskNavigation.Place) -> PageSlide {
            ShownPlace.slide(
                from: ShownPlace(spaceID: "a", place: old), to: ShownPlace(spaceID: "a", place: new), spaces: ["a"],
                tree: tree)
        }
        #expect(slide(.task("dev"), .intention("dev")) == .forward)
        #expect(slide(.artefacts("dev"), .task("dev")) == .backward)
        #expect(slide(.intention("dev"), .board) == .backward)
        #expect(slide(.board, .task("dev")) == .forward)
    }

    @Test func aSpaceComesFromItsSideOfTheList() {
        func slide(_ old: String, _ new: String) -> PageSlide {
            ShownPlace.slide(
                from: ShownPlace(spaceID: old, place: .task("dev")), to: ShownPlace(spaceID: new, place: .board),
                spaces: ["a", "b"], tree: tree)
        }
        #expect(slide("a", "b") == .forward)
        #expect(slide("b", "a") == .backward)
    }
}

@Suite struct TaskPresentationTests {
    private let tree = TaskTree([
        task("share", status: .running, folders: ["api"], criteria: [true, false]),
        task("design", under: "share", status: .done),
        task("dev", under: "share", status: .running, criteria: [true]),
        task("screen", under: "dev", folders: ["mobile-app"]),
        task("alone"),
    ])

    @Test func aStageAndItsStatusGoBothWays() {
        for stage in Stage.allCases {
            #expect(TaskPresentation.stage(TaskPresentation.status(stage)) == stage)
        }
        #expect(TaskPresentation.stage(.UNRECOGNIZED(42)) == .todo)
    }

    @Test func aCardCountsWhatIsUnderItsTask() {
        #expect(
            TaskPresentation.lines(of: "share", in: tree) == [
                MetaLine(.folder, "api, mobile-app"), MetaLine(.checklist, "1 of 3 sub-tasks"),
                MetaLine(.criterion, "2 of 3 criteria"),
            ])
        #expect(TaskPresentation.lines(of: "alone", in: tree).isEmpty)
    }

    @Test func aBlockNamesTheFolderOrCountsTheSubtasks() throws {
        let share = TaskPresentation.summary(of: try #require(tree.task("share")), in: tree, now: now)
        #expect(share.meta == [MetaLine(.checklist, "1/3")])
        #expect(share.stage == .running)
        #expect(share.age == "2m")
        let screen = TaskPresentation.summary(of: try #require(tree.task("screen")), in: tree, now: now)
        #expect(screen.meta == [MetaLine(.folder, "mobile-app")])
    }

    @Test func anEmptySpaceShowsItsNameAlone() {
        let empty = Hubloo_V1_Space.with { $0.name = "Home" }
        #expect(TaskPresentation.summary(of: empty, now: now) == WorkSummary(id: "", name: "Home"))
        let busy = Hubloo_V1_Space.with {
            $0.name = "Home"
            $0.taskCount = 4
            $0.doneCount = 1
            $0.status = .blocked
            $0.updateTime = Google_Protobuf_Timestamp(date: now.addingTimeInterval(-3600))
        }
        let summary = TaskPresentation.summary(of: busy, now: now)
        #expect(summary.meta == [MetaLine(.checklist, "1/4")])
        #expect(summary.age == "1h")
        #expect(summary.stage == nil, "where its tasks stand shows on its board")
    }

    @Test func theFoldersOfASubtaskAreOne() throws {
        let listed = tree.folders(of: "share")
        let leaf = FolderChoices(task: try #require(tree.task("screen")), tree: tree, folders: listed)
        #expect(leaf.isSingle)
        #expect(leaf.toggling(listed[0]).map(\.name) == ["api"], "another folder takes its place")
        #expect(leaf.toggling(listed[1]).isEmpty, "its own folder leaves")
    }

    @Test func aTaskKeepsTheFoldersOfItsSubtasks() throws {
        let choices = FolderChoices(task: try #require(tree.task("share")), tree: tree, folders: [])
        #expect(choices.all.map(\.name) == ["api", "mobile-app"], "a folder out of the list still shows")
        #expect(!choices.isSingle)
        #expect(choices.isInherited(choices.all[1]))
        #expect(choices.isChosen(choices.all[1]))
        #expect(!choices.isInherited(choices.all[0]))
        #expect(choices.toggling(choices.all[0]).isEmpty)
    }

    @Test func theDeletionSaysWhatGoesWithIt() throws {
        let share = TaskDeletion(try #require(tree.task("share")), in: tree)
        #expect(share.confirmation.title == "Delete “Title share”?")
        #expect(share == .task(id: "share", title: "Title share", subtasks: 3))
        #expect(share.confirmation.isDestructive)
        let empty = TaskDeletion(Hubloo_V1_Space.with { $0.name = "Home" })
        #expect(empty.confirmation.message == "It is empty.")
    }

    @Test func artefactsAreFoundByNameAndKind() {
        let artefacts: [Hubloo_V1_Artefact] = [
            .with {
                $0.name = "Écran.png"
                $0.kind = .image
            },
            .with {
                $0.name = "Report.md"
                $0.kind = .file
            },
        ]
        #expect(ArtefactsPage.found("ecran", kind: .unspecified, in: artefacts).map(\.name) == ["Écran.png"])
        #expect(ArtefactsPage.found(" ", kind: .file, in: artefacts).map(\.name) == ["Report.md"])
        #expect(ArtefactsPage.found("report", kind: .image, in: artefacts).isEmpty)
    }

    @Test func anAddressMayLeaveItsSchemeOut() {
        #expect(ArtefactFiles.address("figma.com/file") == "https://figma.com/file")
        #expect(ArtefactFiles.address("http://localhost:3000") == "http://localhost:3000")
    }
}

@Suite struct TaskGraphTests {
    @Test func placesATaskAfterThoseItWaitsFor() {
        let tree = TaskTree([
            task("share"), task("design", under: "share", status: .done), task("dev", under: "share"),
            task("model", under: "dev"), task("routes", under: "dev", waits: ["model"]),
            task("screen", under: "dev", waits: ["routes", "design", "gone"]), task("docs", under: "dev"),
        ])

        let graph = TaskGraph(of: "dev", in: tree)

        #expect(graph.nodes.map(\.id) == ["model", "routes", "screen", "docs", "design"])
        #expect(graph.nodes.map(\.column) == [0, 1, 2, 0, 0])
        #expect(graph.nodes.map(\.row) == [0, 0, 0, 1, 2])
        #expect(graph.nodes.map(\.isOutside) == [false, false, false, false, true])
        #expect(
            graph.links == [
                .init(from: "model", to: "routes"), .init(from: "routes", to: "screen"),
                .init(from: "design", to: "screen"),
            ])
    }

    @Test func aCycleDoesNotLoop() {
        let tree = TaskTree([
            task("top"), task("a", under: "top", waits: ["b"]), task("b", under: "top", waits: ["a"]),
        ])
        #expect(TaskGraph(of: "top", in: tree).nodes.count == 2)
    }
}
