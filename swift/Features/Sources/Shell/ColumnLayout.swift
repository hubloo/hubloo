import CoreGraphics
import DesignSystem
import FeatureCore

/// ColumnWidths are the widths of the three columns of the window.
public struct ColumnWidths: Equatable, Sendable {
    public var sidebar: CGFloat
    /// chat is the width of the centre, which the chats shown side by side share.
    public var chat: CGFloat
    /// inspector is the width of the last column, the inspector or the small chat of a task in its
    /// place: 0 while it is hidden.
    public var inspector: CGFloat
}

/// ColumnLayout shares the width of the window between the sidebar, the chats and the inspector.
/// Each column keeps its minimum, and a chat never goes under its own: when the window narrows, the
/// inspector gives way first, then the sidebar. Chats side by side share the centre equally, and
/// when the window cannot hold them with the inspector, the inspector hides for that view. The
/// widths the user chose are kept at the actual size and follow the zoom, as the tokens do; the
/// minimums, which set the narrowest window, keep theirs at every zoom.
///
/// Beside the page of a task, which takes the centre as a chat does, the last column is its small chat
/// rather than the inspector: side says which, nil where the window has none, each having its own
/// minimum and its own width.
public enum ColumnLayout {
    public static let sidebarMinimum = Size.sidebarMinimum
    public static let chatMinimum = Size.chatMinimum
    public static let inspectorMinimum = Size.inspectorMinimum
    public static let sidebarDefault = Size.sidebar
    public static let inspectorDefault = Size.inspector
    public static let taskChatMinimum = Size.taskChatMinimum
    public static let taskChatDefault = Size.taskChat

    /// minimumWidth is the narrowest window that keeps every column at its minimum, the last one being
    /// the inspector.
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

    /// minimumWidthWithInspector is the narrowest window that shows chats side by side and the last
    /// column beside them, every column at its minimum.
    public static func minimumWidthWithInspector(chats: Int, side: SideColumn? = nil) -> CGFloat {
        sidebarMinimum + chatsMinimum(chats) + minimum(of: side)
    }

    /// fitsInspector says a window of width total holds the last column beside chats side by side,
    /// every column at its minimum.
    public static func fitsInspector(total: CGFloat, chats: Int, side: SideColumn? = nil) -> Bool {
        total >= minimumWidthWithInspector(chats: chats, side: side)
    }

    /// resolve shares total between the columns, starting from the widths the user chose, at the
    /// actual size, scaled by zoom; inspector is the width of the last column, nil while it is hidden,
    /// side what that column holds, and chats how many chats share the centre.
    public static func resolve(
        total: CGFloat, sidebar: CGFloat, inspector: CGFloat?, side: SideColumn? = nil, chats: Int = 1,
        zoom: Zoom = .current
    ) -> ColumnWidths {
        let inspector = fitsInspector(total: total, chats: chats, side: side) ? inspector : nil
        let least = minimum(of: side)
        var widths = ColumnWidths(
            sidebar: max(zoom.points(sidebar), sidebarMinimum), chat: 0,
            inspector: inspector.map { max(zoom.points($0), least) } ?? 0)
        var deficit = chatsMinimum(chats) - (total - widths.sidebar - widths.inspector)
        if deficit > 0, inspector != nil {
            let given = min(deficit, widths.inspector - least)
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

    /// inspectorWidth is the width a drag of the edge of the last column asks for, kept between its
    /// minimum and what leaves the chats their own, as the width to keep: at the actual size, out of
    /// zoom.
    public static func inspectorWidth(
        proposed: CGFloat, total: CGFloat, sidebar: CGFloat, side: SideColumn? = nil, chats: Int = 1,
        zoom: Zoom = .current
    ) -> CGFloat {
        clamp(proposed, minimum: minimum(of: side), maximum: total - chatsMinimum(chats) - sidebar) / zoom.factor
    }

    /// minimum is the narrowest the last column gets, at every zoom.
    private static func minimum(of side: SideColumn?) -> CGFloat {
        switch side {
        case .taskChat: taskChatMinimum
        case .inspector, nil: inspectorMinimum
        }
    }

    /// chatsMinimum is the narrowest centre that holds chats side by side, at every zoom.
    private static func chatsMinimum(_ chats: Int) -> CGFloat {
        chatMinimum * CGFloat(max(chats, 1))
    }

    private static func clamp(_ value: CGFloat, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
        max(minimum, min(value, maximum))
    }
}
