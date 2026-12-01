import DesignSystem
import Foundation
import Observation

/// InterfaceZoom is the zoom of the whole interface, which the reader steps through with ⌘+ and ⌘-
/// and puts back with ⌘0, from the View menu. It keeps the zoom in the defaults of the Mac between
/// launches, rather than in the settings iCloud syncs: the right zoom depends on the display, as
/// the width of the columns does. It sets the zoom on the design system, whose tokens every view
/// reads. The app creates one.
@MainActor @Observable
public final class InterfaceZoom {
    /// zoom is the zoom of the interface.
    public private(set) var zoom: Zoom
    /// defaults keep the zoom between launches; nil keeps it in memory alone.
    @ObservationIgnored private let defaults: UserDefaults?
    /// apply hands the zoom to the design system, which the tests replace rather than change the
    /// zoom of every test running beside them.
    @ObservationIgnored private let apply: @MainActor (Zoom) -> Void

    /// defaultsKey is the key of the zoom in the defaults, in percent.
    public static let defaultsKey = "hubloo.window.zoom"

    /// InterfaceZoom starts on the zoom defaults kept, the nearest level to it, the actual size when
    /// they keep none, and hands it to apply at once.
    public init(defaults: UserDefaults? = nil, apply: @escaping @MainActor (Zoom) -> Void = Zoom.apply) {
        self.defaults = defaults
        self.apply = apply
        zoom = (defaults?.object(forKey: Self.defaultsKey) as? Int).map(Zoom.init(percent:)) ?? .actualSize
        apply(zoom)
    }

    /// command is what a shortcut of the zoom does: nil where it would change nothing, at the
    /// largest zoom for ⌘+, the smallest for ⌘-, the actual size for ⌘0, which disables its menu
    /// item; nil for a shortcut that is not one of the zoom.
    public func command(for shortcut: AppShortcut) -> (@MainActor () -> Void)? {
        guard target(of: shortcut) != nil else { return nil }
        // The step is taken from the zoom when the command runs: two presses before the menu
        // updates take two steps.
        return { [weak self] in
            guard let self, let target = self.target(of: shortcut) else { return }
            self.set(target)
        }
    }

    /// target is the zoom shortcut leads to, nil where it changes nothing.
    private func target(of shortcut: AppShortcut) -> Zoom? {
        switch shortcut {
        case .zoomIn: zoom.larger
        case .zoomOut: zoom.smaller
        case .actualSize: zoom == .actualSize ? nil : .actualSize
        default: nil
        }
    }

    /// set changes the zoom, keeps it for the next launches and hands it to the design system.
    private func set(_ zoom: Zoom) {
        guard zoom != self.zoom else { return }
        self.zoom = zoom
        defaults?.set(zoom.percent, forKey: Self.defaultsKey)
        apply(zoom)
    }
}
