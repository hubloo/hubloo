import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ColumnsView lays the sidebar, the card of the centre and the inspector side by side. The edges of
/// the sidebar and of the inspector are dragged to resize them; the widths are kept between launches.
/// The handles are invisible: only the pointer tells them.
struct ColumnsView<Sidebar: View, Center: View, Inspector: View>: View {
    let sidebar: () -> Sidebar
    let center: () -> Center
    let inspector: (() -> Inspector)?
    @AppStorage("hubloo.window.sidebarWidth") private var sidebarWidth = Double(ColumnLayout.sidebarDefault)
    @AppStorage("hubloo.window.inspectorWidth") private var inspectorWidth = Double(ColumnLayout.inspectorDefault)
    @State private var dragStart: CGFloat?
    @Environment(SettingsModel.self) private var settings

    var body: some View {
        GeometryReader { geometry in
            let total = geometry.size.width
            let widths = ColumnLayout.resolve(
                total: total, sidebar: sidebarWidth, inspector: inspector == nil ? nil : inspectorWidth)
            HStack(spacing: 0) {
                sidebar()
                    .frame(width: widths.sidebar)
                center()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .surface(.card)
                    .padding(.vertical, ShellLayout.gutter)
                    .padding(.trailing, ShellLayout.gutter)
                    .frame(width: widths.chat)
                    .overlay(alignment: .leading) {
                        handle { translation in
                            sidebarWidth = Double(
                                ColumnLayout.sidebarWidth(
                                    proposed: (dragStart ?? widths.sidebar) + translation, total: total,
                                    inspector: widths.inspector))
                        } start: {
                            widths.sidebar
                        }
                    }
                if let inspector {
                    inspector()
                        .frame(width: widths.inspector)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .overlay(alignment: .leading) {
                            handle { translation in
                                inspectorWidth = Double(
                                    ColumnLayout.inspectorWidth(
                                        proposed: (dragStart ?? widths.inspector) - translation, total: total,
                                        sidebar: widths.sidebar))
                            } start: {
                                widths.inspector
                            }
                        }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(settings.settings.appearance.animations ? Motion.ample : nil, value: inspector == nil)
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
