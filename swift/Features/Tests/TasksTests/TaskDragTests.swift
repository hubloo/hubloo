import AppKit
import DesignSystem
import FeatureCore
import FeatureTesting
import Kit
import SwiftUI
import Testing

@testable import Tasks

/// A card dragged on a board, over windows off every screen: where it falls, what it writes in the
/// settings and asks the service, and the pages that scroll under it.
@MainActor @Suite struct TaskDragTests {
    @Test func theCardsMoveApartWhereTheCardWouldFall() async throws {
        let board = await CardBoard([task("a"), task("b"), task("c"), task("d")])
        let (first, second) = (try board.frame("a"), try board.frame("b"))
        let step = second.minY - first.minY

        let drag = board.drag("d")
        drag.hover(try board.above("b"))
        try await board.settle { try $0.shown(.todo) == ["a", "d", "b", "c"] }
        #expect(try board.frame("a") == first)
        #expect(try board.frame("b").minY == second.minY + step, "the room of a card, before b")
        #expect(try board.frame("c").minY == second.minY + 2 * step)

        drag.hover(try board.below("c"))
        try await board.settle { try $0.shown(.todo) == ["a", "b", "c", "d"] }
        drag.hover(try board.inside(.running))
        try await board.settle { try $0.shown(.running) == ["d"] }
        #expect(try board.shown(.todo) == ["a", "b", "c"], "its column closes on the place it left")

        drag.cancel()
        try await board.settle { try $0.shown(.todo) == ["a", "b", "c", "d"] }
        #expect(board.order.isEmpty, "a drag given up changes nothing")
        #expect(board.sent.isEmpty)
    }

    @Test func aCardDroppedInItsColumnTakesThePlaceAndKeepsItsStatus() async throws {
        let board = await CardBoard([task("a"), task("x", status: .running), task("b"), task("c")])

        try await board.move("c", to: try board.above("a"))
        try await board.settle { try $0.shown(.todo) == ["c", "a", "b"] }
        #expect(board.order == ["c", "a", "x", "b"])

        try await board.move("c", to: try board.below("a"))
        try await board.settle { try $0.shown(.todo) == ["a", "c", "b"] }
        #expect(board.order == ["a", "x", "c", "b"])

        #expect(board.status("c") == .todo)
        #expect(board.sent.isEmpty, "a status set by hand could stop agents")
    }

    @Test func aCardDroppedWhereItStoodChangesNothing() async throws {
        let board = await CardBoard([task("a"), task("b"), task("c")])
        try await board.move("b", to: try board.above("b"))
        #expect(try board.shown(.todo) == ["a", "b", "c"])
        #expect(board.order.isEmpty, "the tasks still follow the service")
        #expect(board.sent.isEmpty)
    }

    @Test func aCardDroppedInAnotherColumnTakesItsStatusAndThePlace() async throws {
        let board = await CardBoard([
            task("a"), task("b"), task("x", status: .running), task("y", status: .running),
            task("z", status: .running),
        ])
        board.accepts("a", as: .running)

        try await board.move("a", to: try board.above("y"))

        // At once: the card never goes back to its column until the service answers.
        #expect(board.status("a") == .running)
        #expect(board.order == ["b", "x", "a", "y", "z"])
        try await board.settle { !$0.sent.isEmpty }
        try await board.settle { try $0.shown(.running) == ["x", "a", "y", "z"] }
        #expect(try board.shown(.todo) == ["b"])
        #expect(board.sent == [.running])
    }

    @Test func aCardDroppedUnderAColumnFollowsItsLastCard() async throws {
        let board = await CardBoard([
            task("x", status: .running), task("a"), task("b"), task("c"), task("y", status: .done),
        ])
        board.accepts("b", as: .running)
        try await board.move("b", to: try board.below("x"))
        try await board.settle { try $0.shown(.running) == ["x", "b"] }
        #expect(board.order == ["x", "b", "a", "c", "y"])
    }

    @Test(arguments: [[], ["b", "a", "x", "y", "elsewhere"]])
    func aCardTheServiceRefusesGoesBackWithAMessage(order: [String]) async throws {
        let board = await CardBoard([
            task("a"), task("b"), task("x", status: .running), task("y", status: .running),
        ])
        try board.screen.settings.update { $0.order.tasks = order }
        board.screen.transport.on("PATCH", "/v1/tasks/a", failWith: "INTERNAL", status: 500)
        let before = order.isEmpty ? ["a", "b"] : ["b", "a"]
        try await board.settle { try $0.shown(.todo) == before }

        try await board.move("a", to: try board.above("y"))

        try await board.settle { $0.screen.place.failure != nil }
        #expect(board.screen.place.failure == "The status could not be changed")
        try await board.settle { try $0.shown(.todo) == before }
        #expect(try board.shown(.running) == ["x", "y"])
        #expect(board.status("a") == .todo)
        #expect(board.order == order)
    }

    @Test func aRefusalLeavesTheCardsMovedSince() async throws {
        let board = await CardBoard([task("a"), task("b"), task("c"), task("x", status: .running)])
        let answered = DispatchSemaphore(value: 0)
        board.screen.transport.on("PATCH", "/v1/tasks/a") { _ in
            answered.wait()
            throw FakeTransport.Failure(status: 500, code: "INTERNAL")
        }
        // The service answers even as the test fails before it lets it.
        defer { answered.signal() }
        try await board.move("a", to: try board.below("x"))
        try await board.settle { try $0.shown(.running) == ["x", "a"] }
        try await board.move("c", to: try board.above("b"))
        answered.signal()

        try await board.settle { $0.screen.place.failure != nil }
        try await board.settle { try $0.shown(.todo) == ["c", "a", "b"] }
    }

    @Test func anOrderTheSettingsRefuseGoesBackWithAMessage() async throws {
        let board = await CardBoard([task("a"), task("x", status: .running)])
        let newer = Data(#"{"version":99,"value":{}}"#.utf8)
        board.screen.keyValues.set(newer, forKey: SettingsSection.order.key)

        try await board.move("a", to: try board.above("x"))

        #expect(board.screen.place.failure == "The order could not be changed")
        try await board.settle { try $0.shown(.todo) == ["a"] }
        #expect(board.status("a") == .todo)
        #expect(board.sent.isEmpty)
    }

    @Test func thePageOfASpaceScrollsUnderADragNearItsEdges() async throws {
        let screen = await TaskScreen((0..<40).map { task("t\($0)") })
        try await screen.settle { $0.page != nil }
        let page = try #require(screen.page)
        #expect(page.offset == 0)
        let drag = screen.drag("t3")

        drag.hover(CGPoint(x: 100, y: 300))
        #expect(page.offset == 0, "far from the edges")
        drag.hover(CGPoint(x: 100, y: 690))
        try await screen.settle { _ in page.offset == page.end }
        #expect(drag.drop())
        #expect(screen.settings.settings.order.tasks.last == "t3", "at the bottom, which it reached at rest")

        let back = screen.drag("t3")
        back.hover(CGPoint(x: 100, y: page.top + 5))
        try await screen.settle { _ in page.offset == 0 }
        back.cancel()
    }

    @Test func thePageOfATaskScrollsUnderADragNearItsEdges() async throws {
        let subtasks = (0..<40).map { task("t\($0)", under: "share") }
        let screen = await TaskScreen([task("share")] + subtasks)
        screen.place.open("share")
        try await screen.settle { ($0.page?.end ?? 0) > 0 }
        let page = try #require(screen.page)
        let drag = screen.drag("t0")

        drag.hover(CGPoint(x: 100, y: 690))
        try await screen.settle { _ in page.offset > 700 }
        drag.cancel()
    }

    @Test func aBoardWiderThanItsPageScrollsSideways() async throws {
        let screen = await TaskScreen([task("a")], size: CGSize(width: 500, height: 600))
        try await screen.settle { $0.columns != nil }
        let columns = try #require(screen.columns)
        let drag = screen.drag("a")
        drag.hover(CGPoint(x: 465, y: 300))
        try await screen.settle { _ in columns.contentView.bounds.maxX == columns.documentView?.frame.width }
        #expect(drag.drop())
        #expect(screen.store.tasks.tree(of: "spc_1")?.task("a")?.status == .done, "the last column came under it")
    }

    @Test func theSidebarShowsAndWritesTheOrderOfTheBoard() async throws {
        let subtasks = ["a", "b", "c"].map { task($0, under: "share") }
        let board = await CardBoard([task("share")] + subtasks, under: "share")
        let sidebar = Sidebar(of: board.screen)

        try await board.move("c", to: try board.above("a"))
        try await board.settle { try $0.shown(.todo) == ["c", "a", "b"] }
        #expect(board.order == ["c", "a", "b"], "kept in the settings of the user")

        // The row the sidebar shows first goes last: it was c, as on the board.
        try sidebar.move(row: 0, to: 3)
        #expect(board.order == ["a", "b", "c"])
        try await board.settle { try $0.shown(.todo) == ["a", "b", "c"] }
        try sidebar.move(row: 2, to: 1)
        #expect(board.order == ["a", "c", "b"])
        #expect(board.screen.transport.requests.allSatisfy { $0.method == "GET" }, "the service keeps its own order")
    }
}

/// CardBoard is the board of tasks in a window off every screen, whose cards are plain views of AppKit,
/// so that a test finds where each stands.
@MainActor private final class CardBoard {
    let screen: TaskScreen

    /// The board of the tasks at the top of spc_1, or of the sub-tasks of parentID.
    init(_ tasks: [Hubloo_V1_Task], under parentID: String = "") async {
        screen = await TaskScreen(tasks, content: AnyView(CardBoardView(parentID: parentID)))
        // A card stands at its place as soon as it is laid out.
        try? screen.settings.update { $0.appearance.animations = false }
        if !parentID.isEmpty { screen.place.open(parentID) }
        screen.host.layoutSubtreeIfNeeded()
        await eventually("the cards") {
            screen.host.layoutSubtreeIfNeeded()
            return cards.count == tasks.count { $0.parentID == parentID }
        }
    }

    /// The order in the settings.
    var order: [String] { screen.settings.settings.order.tasks }

    /// The statuses sent to the service, the first first.
    var sent: [Hubloo_V1_TaskStatus] {
        screen.transport.requests.filter { $0.method == "PATCH" }.compactMap {
            try? Hubloo_V1_UpdateTaskRequest(serializedBytes: $0.body).status
        }
    }

    func status(_ id: String) -> Hubloo_V1_TaskStatus? { screen.store.tasks.tree(of: "spc_1")?.task(id)?.status }

    /// Makes the service write the status of a task.
    func accepts(_ id: String, as status: Hubloo_V1_TaskStatus) {
        screen.transport.on(
            "PATCH", "/v1/tasks/\(id)",
            answer: Hubloo_V1_UpdateTaskResponse.with { $0.task = task(id, status: status) })
    }

    private var cards: [CardProbeView] {
        func find(_ view: NSView) -> [CardProbeView] {
            ((view as? CardProbeView).map { [$0] } ?? []) + view.subviews.flatMap(find)
        }
        return find(screen.host)
    }

    /// Where the card of a task stands in the window, from its top left corner.
    func frame(_ id: String) throws -> CGRect {
        let card = try #require(cards.first { $0.id == id })
        return card.convert(card.bounds, to: screen.host)
    }

    /// The tasks in the column of a stage, from its top, the card dragged at the room open for it.
    func shown(_ stage: Stage) throws -> [String] {
        let columns = CGFloat(Stage.allCases.count)
        let width = screen.host.bounds.width / columns
        let index = try #require(Stage.allCases.firstIndex(of: stage))
        return try cards.map { ($0.id, try frame($0.id)) }
            .filter { Int($0.1.midX / width) == index }
            .sorted { $0.1.minY < $1.1.minY }
            .map(\.0)
    }

    /// The top of the card of a task, above which a card dropped there goes.
    func above(_ id: String) throws -> CGPoint {
        let frame = try frame(id)
        return CGPoint(x: frame.midX, y: frame.minY + 2)
    }

    /// The bottom of the card of a task, under which a card dropped there goes.
    func below(_ id: String) throws -> CGPoint {
        let frame = try frame(id)
        return CGPoint(x: frame.midX, y: frame.maxY - 2)
    }

    /// A point inside the column of a stage, under its title.
    func inside(_ stage: Stage) throws -> CGPoint {
        let width = screen.host.bounds.width / CGFloat(Stage.allCases.count)
        let index = try #require(Stage.allCases.firstIndex(of: stage))
        return CGPoint(x: (CGFloat(index) + 0.5) * width, y: 100)
    }

    func drag(_ id: String) -> FakeDrag { screen.drag(id) }

    /// Drags the card of a task to point and drops it there, the cards moving apart first.
    func move(_ id: String, to point: CGPoint) async throws {
        let drag = drag(id)
        #expect(drag.hover(point) == .move)
        screen.host.layoutSubtreeIfNeeded()
        #expect(drag.drop())
    }

    func settle(until done: (CardBoard) throws -> Bool) async throws {
        try await screen.settle { _ in (try? done(self)) ?? false }
    }
}

/// CardBoardView is the board of the tasks of one parent, with probes for cards.
private struct CardBoardView: View {
    let parentID: String
    @Environment(Store.self) private var store

    var body: some View {
        TaskColumns(
            tasks: store.tasks.tree(of: "spc_1")?.subtasks(of: parentID) ?? [], stages: Stage.allCases, minHeight: 600
        ) { task in
            CardProbe(id: task.id).frame(height: 50)
        } open: { _ in
        } delete: { _ in
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct CardProbe: NSViewRepresentable {
    let id: String

    func makeNSView(context: Context) -> CardProbeView { CardProbeView(id: id) }
    func updateNSView(_ view: CardProbeView, context: Context) { view.id = id }
}

private final class CardProbeView: NSView {
    var id: String

    init(id: String) {
        self.id = id
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
}

/// Sidebar is the sidebar of the tasks beside a screen, in a window of its own off every screen.
@MainActor private final class Sidebar {
    private let window: NSWindow
    private let host: NSView

    init(of screen: TaskScreen) {
        window = OffscreenWindow(size: CGSize(width: 280, height: 600))
        host = NSHostingView(
            rootView: TaskSidebar()
                .previewEnvironment(
                    .light, store: screen.store, settings: screen.settings, navigation: screen.navigation))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    /// Drags a row of the list before the one at destination, as AppKit ends a drag of its table.
    func move(row: Int, to destination: Int) throws {
        host.layoutSubtreeIfNeeded()
        let table = try #require(Self.table(in: host))
        let source = try #require(table.dataSource)
        let info = FakeDraggingInfo(String(row), type: "com.hubloo.table-list.row", window: window, source: source)
        defer { info.draggingPasteboard.releaseGlobally() }
        let isTaken = source.tableView?(table, acceptDrop: info, row: destination, dropOperation: .above)
        #expect(isTaken == true)
        host.layoutSubtreeIfNeeded()
    }

    private static func table(in view: NSView) -> NSTableView? {
        (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
    }
}
