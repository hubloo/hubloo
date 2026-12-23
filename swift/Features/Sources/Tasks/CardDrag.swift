import DesignSystem
import FeatureCore
import Kit
import Observation
import SwiftUI

/// CardDrag follows the card dragged over a board: where it would fall, which the cards make room for,
/// and the pages of the board, which scroll as it nears their edges.
@MainActor @Observable
final class CardDrag {
    /// taskID is the task whose card hovers the board, nil while none does.
    private(set) var taskID: String?
    /// slot is where a drop puts it.
    private(set) var slot: CardSlot?
    /// scroller scrolls the pages the board stands in.
    @ObservationIgnored let scroller = EdgeScroller()
    /// heights are those of the cards, by the id of their task, and titles those of what stands above the
    /// cards of each column. Nothing draws from them.
    @ObservationIgnored var heights: [String: CGFloat] = [:]
    @ObservationIgnored var titles: [Stage: CGFloat] = [:]

    /// hover moves the card of id to where point, on the board, lies among cards: in one of stages,
    /// columns of one width that fill width.
    func hover(_ id: String, at point: CGPoint, among cards: BoardCards, stages: [Stage], width: CGFloat) {
        guard !stages.isEmpty else { return }
        let column = Int((point.x + Spacing.m / 2) / ((width + Spacing.m) / CGFloat(stages.count)))
        let stage = stages[min(max(column, 0), stages.count - 1)]
        let shown = cards.column(stage, moving: id, to: taskID == id ? slot : nil).map(\.id)
        let others = shown.filter { $0 != id }
        let index = Self.index(
            at: point.y, top: (titles[stage] ?? 0) + Spacing.s, heights: others.map { heights[$0] ?? 0 },
            gap: shown.firstIndex(of: id).map { ($0, heights[id] ?? 0) })
        let next = CardSlot(stage: stage, before: others.indices.contains(index) ? others[index] : nil)
        guard taskID != id || slot != next else { return }
        withAnimation(Motion.standard) { (taskID, slot) = (id, next) }
    }

    /// leave closes the room open, as the card leaves the board or the user gives the drag up.
    func leave() {
        scroller.stop()
        guard taskID != nil else { return }
        withAnimation(Motion.standard) { (taskID, slot) = (nil, nil) }
    }

    /// drop ends the drag and returns where the card falls. Nothing moves: the cards made room for it.
    func drop() -> CardSlot? {
        scroller.stop()
        defer { (taskID, slot) = (nil, nil) }
        return slot
    }

    /// index is how many cards of a column, of the given heights from top, have their middle above
    /// pointer. The room open before the card at gap counts, so that the cards it moves never close it
    /// again.
    static func index(
        at pointer: CGFloat, top: CGFloat, heights: [CGFloat], gap: (index: Int, height: CGFloat)?
    ) -> Int {
        var top = top
        for (index, height) in heights.enumerated() {
            if let gap, gap.index == index { top += gap.height + Spacing.s }
            if pointer <= top + height / 2 { return index }
            top += height + Spacing.s
        }
        return heights.count
    }
}

/// CardDropDelegate takes the card of a task dragged over its board.
@MainActor
struct CardDropDelegate: DropDelegate {
    let drag: CardDrag
    let cards: BoardCards
    let stages: [Stage]
    /// width is the width of the board, that of all its columns.
    let width: CGFloat
    let place: TaskNavigation
    /// take puts the card of a task where it fell.
    let take: (String, CardSlot) -> Void

    /// dragged is the task whose card is dragged, nil when the board holds none such.
    private var dragged: String? {
        place.draggedTaskID.flatMap { id in cards.tasks.contains { $0.id == id } ? id : nil }
    }

    func validateDrop(info: DropInfo) -> Bool { dragged != nil }

    func dropEntered(info: DropInfo) { follow(info.location) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        follow(info.location)
        return DropProposal(operation: dragged == nil ? .forbidden : .move)
    }

    func dropExited(info: DropInfo) { drag.leave() }

    func performDrop(info: DropInfo) -> Bool {
        guard let dragged, let slot = drag.drop() else {
            drag.leave()
            return false
        }
        place.draggedTaskID = nil
        take(dragged, slot)
        return true
    }

    private func follow(_ location: CGPoint) {
        guard let dragged else { return drag.leave() }
        drag.hover(dragged, at: location, among: cards, stages: stages, width: width)
        // The board slides under a pointer that rests, so what it hovers changes.
        drag.scroller.follow(location) { [weak drag] in
            drag?.hover(dragged, at: $0, among: cards, stages: stages, width: width)
        }
    }
}
