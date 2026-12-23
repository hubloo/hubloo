import DesignSystem
import SwiftUI

/// TitleBarControls gathers the bounds of the controls laid on the title bar of the window: a double
/// click on them is theirs, never a zoom of the window.
public struct TitleBarControls: PreferenceKey {
    /// defaultValue holds no control.
    public static let defaultValue: [Anchor<CGRect>] = []

    /// reduce keeps the controls of every view.
    public static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value += nextValue()
    }
}

extension View {
    /// titleBarControl marks the view as a control that may lie on the title bar of the window.
    public func titleBarControl() -> some View {
        anchorPreference(key: TitleBarControls.self, value: .bounds) { [$0] }
    }

    /// chatHeaderRow lays the view as the header of the card of a chat: on the line of the traffic
    /// lights, with "Hubloo" and "Session", and as far above the conversation as under the top of the
    /// card, so it stands centred between them; from the edge of the conversation to the controls of
    /// the window that lie over its end.
    public func chatHeaderRow() -> some View {
        modifier(ChatHeaderRow())
    }
}

/// ChatHeaderRow lays the header of the card of a chat where the header row of the window crosses it.
private struct ChatHeaderRow: ViewModifier {
    @Environment(\.titleBarTopInset) private var titleBarTopInset
    @Environment(\.titleBarTrailingInset) private var titleBarTrailingInset

    func body(content: Content) -> some View {
        content
            .padding(.leading, Spacing.chatSide)
            .padding(.trailing, max(Spacing.chatSide, titleBarTrailingInset))
            .frame(height: Size.profileBlock)
            .padding(.vertical, titleBarTopInset)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension EnvironmentValues {
    /// titleBarTopInset is the gap from the top of the card of the centre to the line of the
    /// controls of the header row, as high as Size.profileBlock: a header laid on that line is
    /// centred on the traffic lights. By default, the card lies a gutter s under the top of the
    /// window, as the window lays it.
    @Entry public var titleBarTopInset: CGFloat = Size.titleBarInset - Spacing.s
    /// cardCornerInset is the gap from the trailing edge of a card to the button in its corner, centred on
    /// the header row: the gap above it, so the button stands as far from the two edges.
    public var cardCornerInset: CGFloat { titleBarTopInset + Size.cardIconInset }
    /// titleBarTrailingInset is the room, from the trailing edge of the card of a chat or a page, that a
    /// control of the window lies over in the header row, such as the button of the inspector while
    /// the inspector is hidden: the header of the card leaves it free.
    @Entry public var titleBarTrailingInset: CGFloat = 0
    /// isFullScreen says the window is in full screen, where the traffic lights hide: the header row
    /// starts from the edge of the window.
    @Entry public var isFullScreen = false
    /// chatArrival is the way the chat comes in as it takes the place of another, or of the tasks; nil for
    /// one that shows at once, as under the first message that opened it.
    @Entry public var chatArrival: PageSlide?
    /// isActiveChat says the chat is the active one of the window, which the keys, the menus and
    /// the inspector follow: a chat alone is. Only the active chat takes the focus as it appears and
    /// offers the window the commands of its dock.
    @Entry public var isActiveChat = true
    /// isInGroup says the chat shows beside the other chats of its group: its title may be dragged
    /// onto another chat, to move it there, or onto the sidebar, to take it out of the group.
    @Entry public var isInGroup = false
    /// isSmallChat says the chat is the small one beside the page of a task, in the last column of the
    /// window: it shows what it is for (TaskChatTitle) in place of its title, and keeps narrow sides.
    @Entry public var isSmallChat = false
    /// bubbleSpan is how far across the chat the messages of the user may run: the whole width of the
    /// small chat, too narrow to keep a gap on their left.
    public var bubbleSpan: BubbleSpan { isSmallChat ? .whole : .share }
    /// takesFocus says the text of the chat takes the focus on its own, as it shows and as its window
    /// comes forward. The small chat of a task leaves the keys to the page, but for the one whose
    /// first message was just sent.
    @Entry public var takesFocus = true
}
