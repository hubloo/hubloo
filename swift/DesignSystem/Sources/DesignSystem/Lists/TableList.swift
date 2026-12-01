import SwiftUI

#if os(macOS)
    import AppKit
#endif

extension EnvironmentValues {
    /// listRowIdentity is the identity of the row of a TableList a view draws: a cell reused for
    /// another row changes it, so a state of the row, such as its hover, starts afresh.
    @Entry public var listRowIdentity: AnyHashable?
}

/// TableList is a long list of rows that scrolls at the pace of the display however many it holds:
/// a table of AppKit lays out the rows by their heights alone, one per shape, and draws only those
/// in sight, each in a cell it reuses as the list scrolls. The rows draw everything, their
/// selection and hover included, as the blocks of the sidebar do.
///
/// A row reads what it shows from observable models, so it follows their changes on its own: the
/// list lays its rows out again only when their ids, their order or their shapes change, and
/// animates the change unless the transaction disables animations. A row lives in a view of its
/// own, out of the environment of the list: the row builder gives it the objects it reads.
///
/// A drag reorders the rows when onMove is given, as List.onMove does; a swipe of two fingers
/// toward the leading edge reveals the actions of the row as round buttons, which a click runs.
public struct TableList<ID: Hashable & Sendable, Row: View>: View {
    let items: [TableListItem<ID>]
    let onMove: ((IndexSet, Int) -> Void)?
    let swipeActions: (ID) -> [TableListAction]
    let row: (ID) -> Row

    /// TableList shows a row for each of items, drawn by row; onMove takes the offsets dragged and
    /// their destination, and swipeActions the actions a swipe reveals.
    public init(
        _ items: [TableListItem<ID>], onMove: ((IndexSet, Int) -> Void)? = nil,
        swipeActions: @escaping (ID) -> [TableListAction] = { _ in [] }, @ViewBuilder row: @escaping (ID) -> Row
    ) {
        self.items = items
        self.onMove = onMove
        self.swipeActions = swipeActions
        self.row = row
    }

    public var body: some View {
        #if os(macOS)
            TableListView(items: items, onMove: onMove, swipeActions: swipeActions, row: row)
        #else
            List {
                ForEach(items, id: \.id) { item in
                    row(item.id)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            ForEach(swipeActions(item.id)) { action in
                                Button(action.title, systemImage: action.symbol.rawValue) { action.perform() }
                                    .tint(action.tint)
                            }
                        }
                }
                .onMove(perform: onMove)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.never)
            .environment(\.defaultMinListRowHeight, 0)
        #endif
    }
}

#if os(macOS)
    /// TableListView puts the rows of a TableList in a table of AppKit.
    private struct TableListView<ID: Hashable & Sendable, Row: View>: NSViewRepresentable {
        let items: [TableListItem<ID>]
        let onMove: ((IndexSet, Int) -> Void)?
        let swipeActions: (ID) -> [TableListAction]
        let row: (ID) -> Row

        func makeCoordinator() -> TableListCoordinator<ID, Row> {
            TableListCoordinator()
        }

        static func dismantleNSView(_ scrollView: NSScrollView, coordinator: TableListCoordinator<ID, Row>) {
            (coordinator.table as? TableListTableView)?.swipe?.tearDown()
        }

        func makeNSView(context: Context) -> NSScrollView {
            let coordinator = context.coordinator
            coordinator.take(self)
            coordinator.items = items
            let table = TableListTableView()
            table.headerView = nil
            table.style = .plain
            table.backgroundColor = .clear
            table.intercellSpacing = .zero
            table.selectionHighlightStyle = .none
            table.gridStyleMask = []
            table.focusRingType = .none
            table.usesAutomaticRowHeights = false
            table.allowsColumnReordering = false
            table.allowsColumnResizing = false
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.draggingDestinationFeedbackStyle = .gap
            table.registerForDraggedTypes([TableListCoordinator<ID, Row>.rowType])
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.dataSource = coordinator
            table.delegate = coordinator
            table.swipe = TableListSwipe(table: table) { [weak coordinator] row in
                coordinator?.actions(forRow: row) ?? []
            }
            coordinator.table = table
            let scrollView = NSScrollView()
            scrollView.documentView = table
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = false
            scrollView.hasHorizontalScroller = false
            scrollView.horizontalScrollElasticity = .none
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets = NSEdgeInsetsZero
            return scrollView
        }

        func updateNSView(_ scrollView: NSScrollView, context: Context) {
            let coordinator = context.coordinator
            coordinator.take(self)
            (coordinator.table as? TableListTableView)?.swipe?.animates =
                context.environment.animatesMotion && !context.environment.accessibilityReduceMotion
            coordinator.apply(items, animated: !context.transaction.disablesAnimations)
            coordinator.follow(context.environment.zoom)
        }
    }

    /// TableListTableView is the table of a TableList: it never takes the focus, so a click on a row
    /// leaves the keyboard where it was, as the rows answer the clicks themselves. It reads no scroll
    /// itself, so its scroll view scrolls off the main thread; its rows read the swipes.
    final class TableListTableView: NSTableView {
        /// The swipe of its rows.
        var swipe: TableListSwipe?

        override var acceptsFirstResponder: Bool { false }
    }

    /// TableListCoordinator feeds the table of a TableList: its rows, their heights by shape, their
    /// cells, the drags that reorder them and the actions of their swipes.
    @MainActor
    private final class TableListCoordinator<ID: Hashable & Sendable, Row: View>: NSObject, NSTableViewDataSource,
        NSTableViewDelegate, NSDraggingSource
    {

        static var rowType: NSPasteboard.PasteboardType { NSPasteboard.PasteboardType("com.hubloo.table-list.row") }
        static var cellIdentifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier("cell") }
        static var rowViewIdentifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier("row") }
        /// The time of an animated change of the rows: that of the standard spring.
        static var animationDuration: TimeInterval { 0.35 }

        weak var table: NSTableView?
        var items: [TableListItem<ID>] = []
        private var onMove: ((IndexSet, Int) -> Void)?
        private var swipeActions: (ID) -> [TableListAction] = { _ in [] }
        private var row: ((ID) -> Row)?
        /// The height of each shape, measured on the first row of the shape: a row never wraps, so
        /// the width of the list leaves it as it is, but a zoom measures them again.
        private var heights: [Int: CGFloat] = [:]
        /// The zoom the heights were measured at.
        private var zoom = Zoom.actualSize
        private lazy var sizer = NSHostingView(rootView: AnyView(EmptyView()))

        func take(_ view: TableListView<ID, Row>) {
            onMove = view.onMove
            swipeActions = view.swipeActions
            row = view.row
        }

        /// apply lays out items, animating the change when animated.
        func apply(_ items: [TableListItem<ID>], animated: Bool) {
            let update = TableListUpdate.between(self.items, items)
            self.items = items
            guard let table, update != .none else { return }
            // The row swiped may move or leave: its actions close first.
            (table as? TableListTableView)?.swipe?.close(animated: false)
            switch update {
            case .none:
                return
            case .reload:
                table.reloadData()
            case .steps(let removed, let inserted, let reshaped):
                run(animated: animated) {
                    table.beginUpdates()
                    table.removeRows(at: removed, withAnimation: animated ? .effectFade : [])
                    table.insertRows(at: inserted, withAnimation: animated ? .effectFade : [])
                    table.endUpdates()
                    if !reshaped.isEmpty { table.noteHeightOfRows(withIndexesChanged: reshaped) }
                }
            case .move(let source, let destination, let reshaped):
                run(animated: animated) {
                    table.moveRow(at: source, to: destination)
                    if !reshaped.isEmpty { table.noteHeightOfRows(withIndexesChanged: reshaped) }
                }
            }
        }

        /// follow measures the shapes again at a new zoom and gives every row its new height, at
        /// once: the rows draw themselves at the new scale.
        func follow(_ zoom: Zoom) {
            guard zoom != self.zoom else { return }
            self.zoom = zoom
            heights = [:]
            guard let table, !items.isEmpty else { return }
            run(animated: false) {
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count))
            }
        }

        private func run(animated: Bool, _ changes: () -> Void) {
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = animated ? Self.animationDuration : 0
            NSAnimationContext.current.allowsImplicitAnimation = animated
            changes()
            NSAnimationContext.endGrouping()
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            items.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            let item = items[row]
            if let height = heights[item.shape] { return height }
            sizer.rootView = AnyView(content(for: item.id))
            let height = max(1, sizer.fittingSize.height.rounded(.up))
            heights[item.shape] = height
            return height
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            // A cell given another row keeps its views, which SwiftUI updates rather than makes
            // again; the identity of the row tells them it changed, so a hover does not follow.
            let id = items[row].id
            let content = IdentifiedRow(id: id, content: content(for: id))
            if let cell = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: nil)
                as? TableListCell<IdentifiedRow<ID, Row>>
            {
                cell.rootView = content
                cell.coordinator = self
                return cell
            }
            let cell = TableListCell(rootView: content)
            cell.identifier = Self.cellIdentifier
            cell.coordinator = self
            return cell
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            false
        }

        private func content(for id: ID) -> Row {
            guard let row else { preconditionFailure("TableList shows a row before it has a builder") }
            return row(id)
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let view =
                tableView.makeView(withIdentifier: Self.rowViewIdentifier, owner: nil) as? TableListRowView
                ?? {
                    let view = TableListRowView()
                    view.identifier = Self.rowViewIdentifier
                    return view
                }()
            view.swipe = (tableView as? TableListTableView)?.swipe
            return view
        }

        func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
            guard let rowView = rowView as? TableListRowView else { return }
            (tableView as? TableListTableView)?.swipe?.rowViewLeft(rowView)
        }

        /// actions are the actions a swipe on the row index reveals.
        func actions(forRow index: Int) -> [TableListAction] {
            items.indices.contains(index) ? swipeActions(items[index].id) : []
        }

        /// beginDrag starts dragging the row of cell, as the pointer moved by event.
        func beginDrag(from cell: NSView, event: NSEvent) -> Bool {
            guard onMove != nil, let table else { return false }
            let row = table.row(for: cell)
            guard items.indices.contains(row) else { return false }
            let pasteboardItem = NSPasteboardItem()
            pasteboardItem.setString(String(row), forType: Self.rowType)
            let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
            let image = NSImage(size: cell.bounds.size)
            if let bitmap = cell.bitmapImageRepForCachingDisplay(in: cell.bounds) {
                cell.cacheDisplay(in: cell.bounds, to: bitmap)
                image.addRepresentation(bitmap)
            }
            item.setDraggingFrame(cell.bounds, contents: image)
            cell.beginDraggingSession(with: [item], event: event, source: self)
            return true
        }

        func draggingSession(
            _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
        ) -> NSDragOperation {
            context == .withinApplication ? .move : []
        }

        func tableView(
            _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            guard onMove != nil, draggedRow(info) != nil else { return [] }
            if dropOperation == .on { tableView.setDropRow(row, dropOperation: .above) }
            return .move
        }

        func tableView(
            _ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            guard let onMove, let from = draggedRow(info) else { return false }
            onMove(IndexSet(integer: from), row)
            return true
        }

        private func draggedRow(_ info: any NSDraggingInfo) -> Int? {
            guard let source = info.draggingSource as? TableListCoordinator, source === self,
                let text = info.draggingPasteboard.string(forType: Self.rowType), let row = Int(text),
                items.indices.contains(row)
            else { return nil }
            return row
        }
    }

    /// IdentifiedRow is a row that tells its views the identity of the row they draw.
    private struct IdentifiedRow<ID: Hashable, Content: View>: View {
        let id: ID
        let content: Content

        var body: some View {
            content.environment(\.listRowIdentity, AnyHashable(id))
        }
    }

    /// TableListCell hosts the row of a cell. It sizes nothing itself, the table giving it its
    /// frame, and starts a drag once the pointer pressed on it moves far enough.
    private final class TableListCell<Content: View>: NSHostingView<Content> {
        /// The distance the pointer moves before a press becomes a drag.
        static var dragThreshold: CGFloat { 4 }

        weak var coordinator: AnyObject?
        private var pressedAt: NSPoint?

        required init(rootView: Content) {
            super.init(rootView: rootView)
            sizingOptions = []
            safeAreaRegions = []
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("TableListCell is made in code")
        }

        override func mouseDown(with event: NSEvent) {
            pressedAt = event.locationInWindow
            super.mouseDown(with: event)
        }

        override func mouseDragged(with event: NSEvent) {
            if let start = pressedAt,
                hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
                    >= Self.dragThreshold
            {
                pressedAt = nil
                if (coordinator as? DragStarting)?.beginDrag(from: self, event: event) == true { return }
            }
            super.mouseDragged(with: event)
        }

        override func mouseUp(with event: NSEvent) {
            pressedAt = nil
            super.mouseUp(with: event)
        }
    }

    /// DragStarting starts the drag of a row from its cell.
    @MainActor
    private protocol DragStarting: AnyObject {
        func beginDrag(from cell: NSView, event: NSEvent) -> Bool
    }

    extension TableListCoordinator: DragStarting {}
#endif
