import SwiftUI

/// LayoutMark names a view whose frame the tests of the window read, to hold the margins of the
/// window to what the design asks.
public enum LayoutMark: Hashable, Sendable {
    /// chatTitle is the title of the chat, or the breadcrumb that takes its place.
    case chatTitle
    /// chatComposer is the composer of the chat, or the mark of a read-only session.
    case chatComposer
    /// composerBand is the surface the lines above the composer stand on while it shows them.
    case composerBand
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
    /// inspectorToggle is the button that hides and shows the inspector, at the end of the header
    /// row.
    case inspectorToggle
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
