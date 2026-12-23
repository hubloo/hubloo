import AppKit
import DesignSystem
import FeatureCore
import FeatureTesting
import Kit
import SwiftUI
import Testing

@testable import Tasks

/// The screens of the tasks in a window, from the board of a space to the page of a task. SwiftUI
/// edits the fields of all its windows with one field editor: these tests run one at a time.
@MainActor @Suite(.serialized) struct TaskScreenTests {
    @Test func aNewTaskOpensWithItsTitleSelectedThenKeepsWhatIsTyped() async throws {
        let screen = await TaskScreen([task("alone")])
        screen.transport.on(
            "POST", "/v1/tasks", answer: Hubloo_V1_CreateTaskResponse.with { $0.task = task("new") })
        screen.transport.on(
            "PATCH", "/v1/tasks/new",
            answer: Hubloo_V1_UpdateTaskResponse.with {
                $0.task = task("new")
                $0.task.title = "Share a ride"
            })

        await NewWork.task(in: screen.store.tasks, navigation: screen.place)

        try await screen.settle { $0.editor != nil }
        let editor = try #require(screen.editor)
        #expect(editor.string == "Title new")
        #expect(editor.selectedRange() == NSRange(location: 0, length: 9))
        editor.insertText("Share a ride", replacementRange: editor.selectedRange())
        try screen.press("\r", code: 0x24)
        try await screen.settle { $0.store.tasks.tree(of: "spc_1")?.task("new")?.title == "Share a ride" }
        #expect(screen.place.namedID == nil, "its page opened again does not edit its title")
        #expect(screen.place.place == .task("new"))
    }

    @Test func theTasksOpenOnTheFirstSpace() async throws {
        let screen = await TaskScreen([task("alone")], in: nil)
        try await screen.settle { $0.place.spaceID == "spc_1" }
    }

    @Test func escapeGivesUpTheTitleThenGoesBack() async throws {
        let screen = await TaskScreen([task("share"), task("dev", under: "share")])
        screen.place.open("share")
        screen.place.startNaming("dev")
        screen.place.open("dev")
        try await screen.settle { $0.editor != nil }
        let editor = try #require(screen.editor)
        editor.insertText("Never kept", replacementRange: editor.selectedRange())

        try screen.press("\u{1B}", code: 0x35)
        try await screen.settle { $0.editor == nil }
        #expect(screen.place.place == .task("dev"), "Escape gave the text up, and nothing more")
        #expect(!screen.transport.requests.contains { $0.method == "PATCH" })

        try screen.press("\u{1B}", code: 0x35)
        try await screen.settle { $0.place.place == .task("share") }
        try screen.press("\u{1B}", code: 0x35)
        try await screen.settle { $0.place.place == .board }
    }

    @Test func aTaskGoneFromElsewhereLeavesItsPage() async throws {
        let screen = await TaskScreen([task("share"), task("alone")])
        screen.place.open("alone")
        try await screen.settle { $0.place.place == .task("alone") }
        screen.transport.on("DELETE", "/v1/tasks/alone", answer: Hubloo_V1_DeleteTaskResponse())
        try await screen.store.tasks.deleteTask("alone")
        try await screen.settle { $0.place.place == .board }
    }

    @Test func aTaskGoneAsAnotherCameLeavesItsPage() async throws {
        let screen = await TaskScreen([task("share"), task("alone")])
        screen.place.open("alone")
        try await screen.settle { $0.store.tasks.page(of: "alone") != nil }
        screen.transport.on(
            "GET", "/v1/spaces/spc_1/tasks",
            answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = [task("share"), task("new")] })
        screen.store.followTasks(of: "mac")
        try await screen.settle { $0.store.tasks.tree(of: "spc_1")?.task("new") != nil }
        try await screen.settle { $0.place.place == .board }
    }

    @Test func aTextTheServiceRefusesStaysInItsField() async throws {
        let screen = await TaskScreen([task("alone")])
        screen.transport.on("PATCH", "/v1/tasks/alone", failWith: "INTERNAL", status: 500)
        screen.place.open("alone")
        screen.place.startNaming("alone")
        try await screen.settle { $0.editor != nil }
        let editor = try #require(screen.editor)
        editor.insertText("Share a ride", replacementRange: editor.selectedRange())
        try screen.press("\r", code: 0x24)
        try await screen.settle { $0.transport.requests.contains { $0.method == "PATCH" } }
        try await screen.settle { $0.field("Share a ride") != nil }
    }

    @Test func aTextBeingTypedIsKeptAsThePageLeaves() async throws {
        let screen = await TaskScreen([task("share"), task("alone")])
        screen.transport.on(
            "PATCH", "/v1/tasks/alone", answer: Hubloo_V1_UpdateTaskResponse.with { $0.task = task("alone") })
        screen.place.open("alone")
        screen.place.startNaming("alone")
        try await screen.settle { $0.editor != nil }
        let editor = try #require(screen.editor)
        editor.insertText("Share a ride", replacementRange: editor.selectedRange())

        screen.place.open("share", remembering: false)

        try await screen.settle { $0.transport.requests.contains { $0.method == "PATCH" } }
        let sent = try #require(screen.transport.requests.last { $0.method == "PATCH" })
        #expect(try Hubloo_V1_UpdateTaskRequest(serializedBytes: sent.body).title == "Share a ride")
    }

    @Test func aCommentNotSentWaitsForThePageToShowAgain() async throws {
        let screen = await TaskScreen([task("alone")])
        screen.place.open("alone")
        try await screen.settle { $0.field(placeholder: "Comment…") != nil }
        try screen.focus(#require(screen.field(placeholder: "Comment…")))
        let editor = try #require(screen.editor)
        editor.insertText("Half a thought", replacementRange: editor.selectedRange())
        try await screen.settle { $0.field("Half a thought") != nil }

        screen.place.openIntention(of: "alone")
        try await screen.settle { $0.field(placeholder: "Comment…") == nil }
        screen.place.open("alone")

        try await screen.settle { $0.field("Half a thought") != nil }
    }

    @Test func aCommandTheServiceRefusesSaysSoAndChangesNothing() async throws {
        let screen = await TaskScreen([task("a"), task("b", criteria: [false])])
        let board = screen.store.tasks
        screen.transport.on("PATCH", "/v1/tasks/a", failWith: "INTERNAL", status: 500)
        screen.transport.on("POST", "/v1/spaces/spc_1/place", failWith: "INTERNAL", status: 500)

        await screen.place.sendStatus(.running, of: "a", to: board).value
        #expect(screen.place.failure == "The status could not be changed")
        #expect(board.tree(of: "spc_1")?.task("a")?.status == .todo)

        await screen.place.sendOrder { try await board.placeSpace("spc_1", before: nil) }.value
        #expect(screen.place.failure == "The order could not be changed")
    }

    @Test func deletingATaskShowsWhatIsAboveItFirst() async throws {
        let screen = await TaskScreen([task("share"), task("dev", under: "share"), task("model", under: "dev")])
        let board = screen.store.tasks
        let tree = try #require(board.tree(of: "spc_1"))
        screen.place.open("model")
        screen.transport.on("DELETE", "/v1/tasks/dev", answer: Hubloo_V1_DeleteTaskResponse())
        try screen.settings.update { $0.order.tasks = ["model", "dev", "elsewhere", "share"] }

        await TaskDeletion(try #require(tree.task("dev")), in: tree)
            .perform(in: board, navigation: screen.place, settings: screen.settings)

        #expect(screen.place.place == .task("share"))
        #expect(board.tree(of: "spc_1")?.tasks.map(\.id) == ["share"], "with the tasks under it")
        #expect(screen.settings.settings.order.tasks == ["elsewhere", "share"], "a task of another Mac stays")
    }

    @Test func aDeletionTheServiceRefusesKeepsTheOrder() async throws {
        let screen = await TaskScreen([task("a"), task("b")])
        try screen.settings.update { $0.order.tasks = ["b", "a"] }
        let tree = try #require(screen.store.tasks.tree(of: "spc_1"))

        await TaskDeletion(try #require(tree.task("a")), in: tree)
            .perform(in: screen.store.tasks, navigation: screen.place, settings: screen.settings)

        #expect(screen.settings.settings.order.tasks == ["b", "a"])
    }
}

@Suite struct ListMoveTests {
    private let ids = ["a", "b", "c"]

    @Test func aRowGoesBeforeTheOneItWasDroppedOn() {
        let raised = ListMove([2], to: 0, in: ids)
        #expect(raised?.id == "c")
        #expect(raised?.before == "a")
        let lowered = ListMove([0], to: 2, in: ids)
        #expect(lowered?.id == "a")
        #expect(lowered?.before == "c")
        let last = ListMove([0], to: 3, in: ids)
        #expect(last?.id == "a")
        #expect(last?.before == nil)
        #expect(ListMove([0], to: 4, in: ids) == last, "under the line that adds a space too")
    }

    @Test func aRowDroppedWhereItStoodMovesNothing() {
        #expect(ListMove([1], to: 1, in: ids) == nil)
        #expect(ListMove([1], to: 2, in: ids) == nil)
        #expect(ListMove([3], to: 0, in: ids) == nil, "the line that adds a space stays last")
        #expect(ListMove([], to: 0, in: ids) == nil)
    }
}
