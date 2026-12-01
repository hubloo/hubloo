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
}

/// TrafficLights measures the room the traffic lights take on the line of the title bar.
public enum TrafficLights {
    /// inset is where a title on the line of the traffic lights may start, from the leading edge of
    /// the window: past the zoom button, whose trailing edge is zoomButtonMaxX, by a small gap; the
    /// width of the design system while the window does not say; none in full screen, where the
    /// traffic lights are hidden.
    public static func inset(zoomButtonMaxX: CGFloat?, isFullScreen: Bool) -> CGFloat {
        if isFullScreen { return 0 }
        guard let zoomButtonMaxX else { return Size.trafficLights }
        return zoomButtonMaxX + Spacing.s
    }
}

extension EnvironmentValues {
    /// trafficLightsInset is where a title on the line of the traffic lights may start, from the
    /// leading edge of the window; the window keeps it up to date.
    @Entry public var trafficLightsInset: CGFloat = Size.trafficLights
}
