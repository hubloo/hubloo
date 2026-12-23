import DesignSystem
import Foundation
import Testing

@testable import Tasks

/// The order the user gives to the tasks, whatever the service lists them in.
@Suite struct TaskOrderTests {
    private func ordered(_ ids: [String], by order: [String]) -> [String] {
        TaskOrder.ordered(ids.map { task($0) }, by: order).map(\.id)
    }

    @Test func tasksNeverPlacedFollowTheService() {
        #expect(ordered(["a", "b", "c"], by: []) == ["a", "b", "c"])
        #expect(ordered(["a", "b", "c"], by: ["of another parent"]) == ["a", "b", "c"])
    }

    @Test func tasksPlacedStandInTheOrderOfTheUser() {
        #expect(ordered(["a", "b", "c"], by: ["c", "of another parent", "a", "b"]) == ["c", "a", "b"])
    }

    @Test func aNewTaskComesFirstAndANewSubtaskLast() {
        #expect(ordered(["new", "a", "b"], by: ["b", "a"]) == ["new", "b", "a"], "the service lists it first")
        #expect(ordered(["a", "b", "new"], by: ["b", "a"]) == ["b", "a", "new"], "the service lists it last")
        #expect(ordered(["newest", "new", "a", "b"], by: ["b", "a"]) == ["newest", "new", "b", "a"])
    }

    @Test func aTaskTheOrderForgotGoesUnderTheOthers() {
        #expect(ordered(["a", "b", "c", "d"], by: ["d", "a"]) == ["d", "a", "b", "c"])
    }

    @Test func theTasksMovedLastComeFirstInTheSettings() {
        #expect(TaskOrder.recording(["b", "a"], in: ["x", "a", "y"]) == ["b", "a", "x", "y"])
    }

    @Test func aRowGoesBeforeAnotherOrLast() {
        #expect(TaskOrder.placing("c", before: "a", in: ["a", "b", "c"]) == ["c", "a", "b"])
        #expect(TaskOrder.placing("a", before: nil, in: ["a", "b", "c"]) == ["b", "c", "a"])
    }

    @Test func aTaskGoesBackWhereItStoodAmongThoseMovedSince() {
        let former = ["a", "b", "c", "d"]
        #expect(TaskOrder.returning("b", as: former, in: ["d", "c", "a", "b"]) == ["d", "b", "c", "a"])
        #expect(TaskOrder.returning("d", as: former, in: ["d", "c", "a", "b"]) == ["c", "d", "a", "b"])
        #expect(TaskOrder.returning("a", as: ["a"], in: ["x", "a"]) == ["x"], "it stood in no order")
    }
}

/// The columns of a board, and what a card dropped on one changes.
@Suite struct BoardCardsTests {
    /// Two columns the order mixes: a, b and c to do, x and y in progress.
    private let cards = BoardCards(
        [
            task("a"), task("x", status: .running), task("b"), task("y", status: .running), task("c"),
            task("z", status: .done),
        ], by: [])

    @Test func aCardStandsInTheColumnOfItsStatusAtItsRank() {
        #expect(cards.column(.todo).map(\.id) == ["a", "b", "c"])
        #expect(cards.column(.running).map(\.id) == ["x", "y"])
        let done = BoardCards(cards.tasks.map { $0.id == "b" ? task("b", status: .running) : $0 }, by: [])
        #expect(done.column(.running).map(\.id) == ["x", "b", "y"], "its status changed, not its rank")
    }

    @Test func aCardDraggedShowsWhereItWouldFall() {
        let slot = CardSlot(stage: .running, before: "y")
        #expect(cards.column(.running, moving: "b", to: slot).map(\.id) == ["x", "b", "y"])
        #expect(cards.column(.todo, moving: "b", to: slot).map(\.id) == ["a", "c"])
        #expect(cards.column(.todo, moving: "b", to: nil).map(\.id) == ["a", "b", "c"])
        #expect(
            cards.column(.running, moving: "b", to: CardSlot(stage: .running, before: "gone")).map(\.id)
                == ["x", "y", "b"])
        #expect(cards.column(.blocked, moving: "b", to: CardSlot(stage: .blocked)).map(\.id) == ["b"])
    }

    @Test func aCardFallsRightBeforeAnother() {
        #expect(
            cards.order(moving: "c", to: CardSlot(stage: .todo, before: "a")) == ["c", "a", "x", "b", "y", "z"])
        #expect(
            cards.order(moving: "a", to: CardSlot(stage: .running, before: "y")) == ["x", "b", "a", "y", "c", "z"])
    }

    @Test func aCardAtTheBottomOfAColumnFollowsItsLastCardAlone() {
        #expect(cards.order(moving: "a", to: CardSlot(stage: .todo)) == ["x", "b", "y", "c", "a", "z"])
        #expect(cards.order(moving: "a", to: CardSlot(stage: .running)) == ["x", "b", "y", "a", "c", "z"])
    }

    @Test func aCardDroppedWhereItStoodMovesNothing() {
        #expect(cards.order(moving: "b", to: CardSlot(stage: .todo, before: "c")) == nil)
        #expect(cards.order(moving: "c", to: CardSlot(stage: .todo)) == nil)
        #expect(
            cards.order(moving: "a", to: CardSlot(stage: .blocked)) == nil, "alone in its column, it keeps its rank")
    }
}

/// Where the pointer opens the room between the cards of a column.
@MainActor @Suite struct CardDragTests {
    /// The cards of a column 40, 100 and 40 points high under a title of 20.
    private let heights: [CGFloat] = [40, 100, 40]

    private func index(at pointer: CGFloat, gap: Int? = nil, height: CGFloat = 40) -> Int {
        CardDrag.index(at: pointer, top: 20, heights: heights, gap: gap.map { ($0, height) })
    }

    @Test func aCardFallsAboveTheOneWhoseTopHalfItHovers() {
        let gap = Spacing.s
        #expect(index(at: 0) == 0, "over the title")
        #expect(index(at: 39) == 0)
        #expect(index(at: 41) == 1)
        #expect(index(at: 60 + gap + 49) == 1)
        #expect(index(at: 60 + gap + 51) == 2)
        #expect(index(at: 1000) == 3)
    }

    @Test func theRoomOpenCountsInWhatThePointerHovers() {
        // The room before the second card pushes it down.
        #expect(index(at: 60 + Spacing.s + 51, gap: 1) == 1)
        #expect(index(at: 60 + Spacing.s + 40 + Spacing.s + 51, gap: 1) == 2)
    }

    @Test(arguments: [CGFloat(10), 40, 200]) func theRoomNeverFlickersUnderAPointerThatRests(height: CGFloat) {
        for pointer in stride(from: CGFloat(0), to: 500, by: 1) {
            for gap in [nil, 0, 1, 2, 3] {
                let opened = index(at: pointer, gap: gap, height: height)
                #expect(index(at: pointer, gap: opened, height: height) == opened)
            }
        }
    }
}
