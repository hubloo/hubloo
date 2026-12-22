import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ColumnsView lays the sidebar, the cards of the centre and the inspector side by side. The edges
/// of the sidebar and of the inspector are dragged to resize them; the widths are kept between
/// launches, at the actual size, and follow the zoom. The handles are invisible: only the pointer
/// tells them. The centre lays its own cards, as many as chats share it, each kept at its minimum
/// width.
struct ColumnsView<Sidebar: View, Center: View, Inspector: View>: View {
    /// chats is how many chats share the centre.
    var chats = 1
    /// holdsTaskChat says the last column is the small chat of a task rather than the inspector.
    var holdsTaskChat = false
    let sidebar: () -> Sidebar
    let center: () -> Center
    let inspector: (() -> Inspector)?
    @AppStorage("hubloo.window.sidebarWidth") private var sidebarWidth = Double(ColumnLayout.sidebarDefault)
    @AppStorage("hubloo.window.inspectorWidth") private var inspectorWidth = Double(ColumnLayout.inspectorDefault)
    @State private var dragStart: CGFloat?
    @Environment(SettingsModel.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let total = geometry.size.width
            let widths = ColumnLayout.resolve(
                total: total, sidebar: sidebarWidth, inspector: inspector == nil ? nil : inspectorWidth, chats: chats)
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
                if let inspector, widths.inspector > 0 {
                    inspector()
                        .column(holdsTaskChat ? .taskChat : .inspector)
                        .frame(width: widths.inspector)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .overlay(alignment: .leading) {
                            handle { translation in
                                inspectorWidth = Double(
                                    ColumnLayout.inspectorWidth(
                                        proposed: (dragStart ?? widths.inspector) - translation, total: total,
                                        sidebar: widths.sidebar, chats: chats))
                            } start: {
                                widths.inspector
                            }
                        }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(
                settings.settings.appearance.animates(reduceMotion: reduceMotion) ? Motion.ample : nil,
                value: inspector == nil)
        }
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
