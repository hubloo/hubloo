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
}
