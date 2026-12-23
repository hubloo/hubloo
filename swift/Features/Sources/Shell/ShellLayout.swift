import DesignSystem
import FeatureCore
import SwiftUI

/// ShellLayout holds the measures of the window.
public enum ShellLayout {
    /// minimumHeight is the shortest window.
    public static let minimumHeight = Size.windowMinimumHeight
    /// gutter is the gap around the card of the chat, part of the frame of the window: it keeps its
    /// size at every zoom.
    public static let gutter = Zoom.with(.actualSize) { Spacing.s }
    /// titleBarStrip is the height of the top of the window where a double click fills the screen,
    /// as on a title bar: the header row.
    public static let titleBarStrip = Size.titleBar
    /// cardHeaderInset is the gap from the top of the card of the chat to the line of the controls of
    /// the header row, which its header is centred on. The controls of a large zoom fill the header
    /// row: the header of the card then starts at the top of the card, never above it.
    public static var cardHeaderInset: CGFloat { max(Size.titleBarInset - gutter, 0) }
    /// cardCornerInset is the gap from the edges of a card to the button in its corner, on the header row.
    static var cardCornerInset: CGFloat { cardHeaderInset + Size.cardIconInset }
    /// inspectorToggleInset is the gap from the trailing edge of the window to the button of the
    /// inspector: over the inspector, the margin of its blocks; over a card, in its corner.
    static func inspectorToggleInset(isOnCard: Bool) -> CGFloat {
        isOnCard ? gutter + cardCornerInset : Spacing.m
    }
    /// hiddenInspectorHeaderInset is the room the header of the card of the chat leaves free at its
    /// trailing end while the inspector is hidden: the button of the inspector, from the edge of the
    /// card, and a gap. The small chat of a task, a card too, leaves it while it shows.
    public static var hiddenInspectorHeaderInset: CGFloat {
        cardCornerInset + Size.iconButton + Spacing.s
    }
}

extension View {
    /// cardHeader lays the header of the card of the centre on the header row of the window, clear of the
    /// button of the last column when the card runs under it, that column hidden.
    func cardHeader(underToggle: Bool) -> some View {
        environment(\.titleBarTopInset, ShellLayout.cardHeaderInset)
            .environment(\.titleBarTrailingInset, underToggle ? ShellLayout.hiddenInspectorHeaderInset : 0)
    }
}
