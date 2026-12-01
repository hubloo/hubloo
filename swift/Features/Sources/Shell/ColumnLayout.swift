import CoreGraphics
import DesignSystem

/// ColumnWidths are the widths of the three columns of the window.
public struct ColumnWidths: Equatable, Sendable {
    public var sidebar: CGFloat
    /// chat is the width of the centre, which the chats shown side by side share.
    public var chat: CGFloat
    /// inspector is 0 while the inspector is hidden.
    public var inspector: CGFloat
}

/// ColumnLayout shares the width of the window between the sidebar, the chats and the inspector.
/// Each column keeps its minimum, and a chat never goes under its own: when the window narrows, the
/// inspector gives way first, then the sidebar. Chats side by side share the centre equally, and
/// when the window cannot hold them with the inspector, the inspector hides for that view. The
/// widths the user chose are kept at the actual size and follow the zoom, as the tokens do; the
/// minimums, which set the narrowest window, keep theirs at every zoom.
public enum ColumnLayout {
    public static let sidebarMinimum = Size.sidebarMinimum
    public static let chatMinimum = Size.chatMinimum
    public static let inspectorMinimum = Size.inspectorMinimum
    public static let sidebarDefault = Size.sidebar
    public static let inspectorDefault = Size.inspector

    /// minimumWidth is the narrowest window that keeps every column at its minimum.
    public static let minimumWidth = sidebarMinimum + chatMinimum + inspectorMinimum

    /// minimumWidth is the narrowest window that shows chats side by side at their minimum: a chat
    /// alone with the inspector, several without it.
    public static func minimumWidth(chats: Int) -> CGFloat {
        max(minimumWidth, sidebarMinimum + chatsMinimum(chats))
    }

    /// chatsThatFit is how many chats side by side a window of width holds at their minimum, one at
    /// least.
    public static func chatsThatFit(width: CGFloat) -> Int {
        max(Int((width - sidebarMinimum) / chatMinimum), 1)
    }

    /// minimumWidthWithInspector is the narrowest window that shows chats side by side and the
    /// inspector beside them, every column at its minimum.
    public static func minimumWidthWithInspector(chats: Int) -> CGFloat {
        sidebarMinimum + chatsMinimum(chats) + inspectorMinimum
    }

    /// fitsInspector says a window of width total holds the inspector beside chats side by side,
    /// every column at its minimum.
    public static func fitsInspector(total: CGFloat, chats: Int) -> Bool {
        total >= minimumWidthWithInspector(chats: chats)
    }

    /// resolve shares total between the columns, starting from the widths the user chose, at the
    /// actual size, scaled by zoom; inspector is nil while the inspector is hidden, and chats is how
    /// many chats share the centre.
    public static func resolve(
        total: CGFloat, sidebar: CGFloat, inspector: CGFloat?, chats: Int = 1, zoom: Zoom = .current
    ) -> ColumnWidths {
        let inspector = fitsInspector(total: total, chats: chats) ? inspector : nil
        var widths = ColumnWidths(
            sidebar: max(zoom.points(sidebar), sidebarMinimum), chat: 0,
            inspector: inspector.map { max(zoom.points($0), inspectorMinimum) } ?? 0)
        var deficit = chatsMinimum(chats) - (total - widths.sidebar - widths.inspector)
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
    /// and what leaves the chats their own, as the width to keep: at the actual size, out of zoom.
    public static func sidebarWidth(
        proposed: CGFloat, total: CGFloat, inspector: CGFloat, chats: Int = 1, zoom: Zoom = .current
    ) -> CGFloat {
        clamp(proposed, minimum: sidebarMinimum, maximum: total - chatsMinimum(chats) - inspector) / zoom.factor
    }

    /// inspectorWidth is the width a drag of the edge of the inspector asks for, kept between its
    /// minimum and what leaves the chats their own, as the width to keep: at the actual size, out of
    /// zoom.
    public static func inspectorWidth(
        proposed: CGFloat, total: CGFloat, sidebar: CGFloat, chats: Int = 1, zoom: Zoom = .current
    ) -> CGFloat {
        clamp(proposed, minimum: inspectorMinimum, maximum: total - chatsMinimum(chats) - sidebar) / zoom.factor
    }

    /// chatsMinimum is the narrowest centre that holds chats side by side, at every zoom.
    private static func chatsMinimum(_ chats: Int) -> CGFloat {
        chatMinimum * CGFloat(max(chats, 1))
    }

    private static func clamp(_ value: CGFloat, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
        max(minimum, min(value, maximum))
    }
}
