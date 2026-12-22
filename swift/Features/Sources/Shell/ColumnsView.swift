import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ColumnsView lays the sidebar, the cards of the centre and the last column side by side. The edges of the
/// sidebar and of the last column are dragged to resize them; the widths are kept between launches, at the
/// actual size, and follow the zoom. The small chat of a task, in place of the inspector, keeps a width of
/// its own. The handles are invisible: only the pointer tells them. The centre lays its own cards, as many
/// as chats share it, each kept at its minimum width.
///
/// The last column slides in and out with what it holds, the centre making room for it. It follows the
/// change rather than take part in it, so the page or the chat that comes with it moves on its own.
struct ColumnsView<Sidebar: View, Center: View, Side: View>: View {
    /// chats is how many chats share the centre.
    private let chats: Int
    /// pane is what the last column holds, nil while it is hidden.
    private let pane: SidePane?
    private let sidebar: () -> Sidebar
    private let center: () -> Center
    private let side: (SidePane) -> Side
    /// shown is what the last column holds on screen: it keeps it while it leaves.
    @State private var shown: SidePane?
    @AppStorage("hubloo.window.sidebarWidth") private var sidebarWidth = Double(ColumnLayout.sidebarDefault)
    @AppStorage("hubloo.window.inspectorWidth") private var inspectorWidth = Double(ColumnLayout.inspectorDefault)
    @AppStorage("hubloo.window.taskChatWidth") private var taskChatWidth = Double(ColumnLayout.taskChatDefault)
    @State private var dragStart: CGFloat?

    /// ColumnsView lays pane, drawn by side, beside center, which chats share.
    init(
        chats: Int = 1, pane: SidePane?, @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder center: @escaping () -> Center, @ViewBuilder side: @escaping (SidePane) -> Side
    ) {
        self.chats = chats
        self.pane = pane
        self.sidebar = sidebar
        self.center = center
        self.side = side
        _shown = State(initialValue: pane)
    }

    var body: some View {
        GeometryReader { geometry in
            let total = geometry.size.width
            let column = shown?.column
            let widths = ColumnLayout.resolve(
                total: total, sidebar: sidebarWidth, inspector: column.map { CGFloat(sideWidth(of: $0).wrappedValue) },
                side: column, chats: chats)
            HStack(spacing: 0) {
                sidebar()
                    .frame(width: widths.sidebar)
                    .column(.sidebar)
                center()
                    .column(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, ShellLayout.gutter)
                    .padding(.trailing, ShellLayout.gutter)
                    .frame(width: widths.chat)
                    .overlay(alignment: .leading) {
                        handle { translation in
                            sidebarWidth = Double(
                                ColumnLayout.sidebarWidth(
                                    proposed: (dragStart ?? widths.sidebar) + translation, total: total,
                                    inspector: widths.inspector, chats: chats))
                        } start: {
                            widths.sidebar
                        }
                    }
                if let shown, let column, widths.inspector > 0 {
                    side(shown)
                        .column(column == .inspector ? .inspector : .taskChat)
                        .frame(width: widths.inspector)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .overlay(alignment: .leading) {
                            handle { translation in
                                sideWidth(of: column).wrappedValue = Double(
                                    ColumnLayout.inspectorWidth(
                                        proposed: (dragStart ?? widths.inspector) - translation, total: total,
                                        sidebar: widths.sidebar, side: column, chats: chats))
                            } start: {
                                widths.inspector
                            }
                        }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .onChange(of: pane, initial: true) { _, pane in
            guard pane != shown else { return }
            // One gives its place to another at once, as the chats do.
            let moves = (shown == nil) != (pane == nil)
            withAnimation(moves ? Motion.standard : nil) { shown = pane }
        }
    }

    /// sideWidth is the width the user gave column, which its edge changes.
    private func sideWidth(of column: SideColumn) -> Binding<Double> {
        column == .inspector ? $inspectorWidth : $taskChatWidth
    }

    /// handle is the invisible strip on the edge of a column that resizes it: change receives the
    /// distance dragged, start the width the drag starts from.
    private func handle(change: @escaping (CGFloat) -> Void, start: @escaping () -> CGFloat) -> some View {
        Color.clear
            .frame(width: ShellLayout.gutter)
            .contentShape(.rect)
            .offset(x: -Spacing.xxs)
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: Spacing.hairline, coordinateSpace: .global)
                    .onChanged { value in
                        if dragStart == nil { dragStart = start() }
                        change(value.translation.width)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .accessibilityHidden(true)
    }
}

/// SidePane is what the last column of the window holds.
enum SidePane: Hashable {
    /// The inspector of a session.
    case session(String)
    /// The place of the inspector of a session to come: the new chat of a task, then the chat beside of ⌘D.
    case newChat
    case empty
    /// The small chat beside the page of a task.
    case taskChat(String)

    /// column is the column it makes, which sets its width.
    var column: SideColumn {
        if case .taskChat(let taskID) = self { .taskChat(taskID) } else { .inspector }
    }
}

/// ShellColumn is a column of the window, a group VoiceOver names and the keyboard moves across.
enum ShellColumn: CaseIterable {
    case sidebar
    case center
    case inspector
    case taskChat

    /// title is what VoiceOver calls the column.
    var title: String {
        switch self {
        case .sidebar: String(localized: "Sidebar", bundle: #bundle)
        case .center: String(localized: "Conversation", bundle: #bundle)
        case .inspector: String(localized: "Inspector", bundle: #bundle)
        case .taskChat: String(localized: "Chat", bundle: #bundle)
        }
    }
}

extension View {
    /// column makes the view a column of the window: one group for VoiceOver, and one section the
    /// focus moves into and out of as a whole, in the order the columns are laid.
    fileprivate func column(_ column: ShellColumn) -> some View {
        accessibilityElement(children: .contain)
            .accessibilityLabel(column.title)
            .focusSection()
    }
}
