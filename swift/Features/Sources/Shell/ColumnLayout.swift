import CoreGraphics
import DesignSystem

/// ColumnWidths are the widths of the three columns of the window.
public struct ColumnWidths: Equatable, Sendable {
    public var sidebar: CGFloat
    public var chat: CGFloat
    /// inspector is 0 while the inspector is hidden.
    public var inspector: CGFloat
}

/// ColumnLayout shares the width of the window between the sidebar, the chat and the inspector. Each
/// column keeps its minimum, and the chat never goes under its own: when the window narrows, the
/// inspector gives way first, then the sidebar. The widths the user chose are kept at the actual
/// size and follow the zoom, as the tokens do; the minimums, which set the narrowest window, keep
/// theirs at every zoom.
public enum ColumnLayout {
    public static let sidebarMinimum = Size.sidebarMinimum
    public static let chatMinimum = Size.chatMinimum
    public static let inspectorMinimum = Size.inspectorMinimum
    public static let sidebarDefault = Size.sidebar
    public static let inspectorDefault = Size.inspector

    /// minimumWidth is the narrowest window that keeps every column at its minimum.
    public static let minimumWidth = sidebarMinimum + chatMinimum + inspectorMinimum

    /// resolve shares total between the columns, starting from the widths the user chose, at the
    /// actual size, scaled by zoom; inspector is nil while the inspector is hidden.
    public static func resolve(
        total: CGFloat, sidebar: CGFloat, inspector: CGFloat?, zoom: Zoom = .current
    ) -> ColumnWidths {
        var widths = ColumnWidths(
            sidebar: max(zoom.points(sidebar), sidebarMinimum), chat: 0,
            inspector: inspector.map { max(zoom.points($0), inspectorMinimum) } ?? 0)
        var deficit = chatMinimum - (total - widths.sidebar - widths.inspector)
        if deficit > 0, inspector != nil {
            let given = min(deficit, widths.inspector - inspectorMinimum)
            widths.inspector -= given
            deficit -= given
        }
        if deficit > 0 {
            widths.sidebar -= min(deficit, widths.sidebar - sidebarMinimum)
        }
        widths.chat = max(total - widths.sidebar - widths.inspector, 0)
        return widths
    }

    /// sidebarWidth is the width a drag of the edge of the sidebar asks for, kept between its minimum
    /// and what leaves the chat its own, as the width to keep: at the actual size, out of zoom.
    public static func sidebarWidth(
        proposed: CGFloat, total: CGFloat, inspector: CGFloat, zoom: Zoom = .current
    ) -> CGFloat {
        clamp(proposed, minimum: sidebarMinimum, maximum: total - chatMinimum - inspector) / zoom.factor
    }

    /// inspectorWidth is the width a drag of the edge of the inspector asks for, kept between its
    /// minimum and what leaves the chat its own, as the width to keep: at the actual size, out of
    /// zoom.
    public static func inspectorWidth(
        proposed: CGFloat, total: CGFloat, sidebar: CGFloat, zoom: Zoom = .current
    ) -> CGFloat {
        clamp(proposed, minimum: inspectorMinimum, maximum: total - chatMinimum - sidebar) / zoom.factor
    }

    private static func clamp(_ value: CGFloat, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
        max(minimum, min(value, maximum))
    }
}
