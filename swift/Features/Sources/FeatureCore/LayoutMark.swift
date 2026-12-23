import SwiftUI

/// LayoutMark names a view whose frame the tests of the window read, to hold the margins of the
/// window to what the design asks.
public enum LayoutMark: Hashable, Sendable {
    /// chatTitle is the title of the chat, or the breadcrumb that takes its place.
    case chatTitle
    /// conversation is the conversation of the chat, under its title.
    case conversation
    /// chatComposer is the composer of the chat, or the mark of a read-only session.
    case chatComposer
    /// composerLines is the pills of the lines the composer pins above its bubble while it shows
    /// them.
    case composerLines
    /// composerSuggestions is the "/" or "@" list the composer opens above itself.
    case composerSuggestions
    /// appName is the name of the app, at the top of the sidebar.
    case appName
    /// viewSwitcher is the switcher of the views of the sidebar.
    case viewSwitcher
    /// newSession is the "+" of a new session, at the top of the sidebar.
    case newSession
    /// inspectorTitle is "Session", at the top of the inspector.
    case inspectorTitle
    /// taskChatTitle is "Edit the task", at the top of the small chat of a task.
    case taskChatTitle
    /// inspectorToggle is the button that hides and shows the inspector, at the end of the header
    /// row.
    case inspectorToggle
    /// The button in the corner of the card of a page: the "…" of a space.
    case pageCorner
}

/// LayoutMarks gathers the bounds of the marked views; nothing reads it in the app.
public struct LayoutMarks: PreferenceKey {
    /// defaultValue marks nothing.
    public static let defaultValue: [LayoutMark: Anchor<CGRect>] = [:]

    /// reduce keeps the marks of every view.
    public static func reduce(
        value: inout [LayoutMark: Anchor<CGRect>], nextValue: () -> [LayoutMark: Anchor<CGRect>]
    ) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// layoutMark marks the bounds of the view with mark, beside the marks of the views it holds.
    public func layoutMark(_ mark: LayoutMark) -> some View {
        transformAnchorPreference(key: LayoutMarks.self, value: .bounds) { $0[mark] = $1 }
    }
}
