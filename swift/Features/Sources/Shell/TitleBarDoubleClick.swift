import DesignSystem
import FeatureCore
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// TitleBarAction is what a double click on the title bar of a window does, as the user chose it in
/// the settings of the Mac (Bureau et Dock).
public enum TitleBarAction: Equatable, Sendable {
    /// The window fills the screen but the menu bar and the Dock, and goes back on the next one.
    case zoom
    /// The window goes into the Dock.
    case minimize
    /// Nothing happens.
    case none

    /// from reads the choice of the preferences: AppleActionOnDoubleClick, or the older
    /// AppleMiniaturizeOnDoubleClick when only it is set. A Mac that says nothing zooms, as does a
    /// choice this version does not know.
    public static func from(action: String?, miniaturizes: Bool?) -> TitleBarAction {
        switch action {
        case "Minimize": .minimize
        case "None": .none
        case nil: miniaturizes == true ? .minimize : .zoom
        default: .zoom
        }
    }

    /// current is the choice of the user, in the preferences of the Mac.
    public static func current(_ defaults: UserDefaults = .standard) -> TitleBarAction {
        from(
            action: defaults.string(forKey: "AppleActionOnDoubleClick"),
            miniaturizes: defaults.object(forKey: "AppleMiniaturizeOnDoubleClick") as? Bool)
    }
}

/// TitleBarClick tells whether a double click lands on the title bar of the window: in the strip at
/// its top, the line of the traffic lights, and on none of the controls laid there.
public enum TitleBarClick {
    /// isOnTitleBar says point, from the top leading corner of the window, lies in the strip of
    /// height stripHeight out of every rectangle of controls.
    public static func isOnTitleBar(_ point: CGPoint, stripHeight: CGFloat, controls: [CGRect]) -> Bool {
        point.y >= 0 && point.y < stripHeight && !controls.contains { $0.contains(point) }
    }
}

#if os(macOS)
    /// TitleBarDoubleClick does what the Mac does on a double click of a title bar, which the
    /// content laid over the hidden title bar would otherwise swallow. It watches the clicks of its
    /// window without taking any: the buttons, the fields and the drag of the window keep theirs.
    struct TitleBarDoubleClick: NSViewRepresentable {
        let stripHeight: CGFloat
        let controls: [CGRect]
        /// onTrafficLights receives where a title past the traffic lights may start, each time the
        /// window moves them.
        let onTrafficLights: (CGFloat) -> Void

        func makeNSView(context: Context) -> TitleBarWatcher {
            TitleBarWatcher()
        }

        func updateNSView(_ view: TitleBarWatcher, context: Context) {
            view.stripHeight = stripHeight
            view.controls = controls
            view.onTrafficLights = onTrafficLights
        }

        static func dismantleNSView(_ view: TitleBarWatcher, coordinator: ()) {
            view.stopWatching()
        }
    }

    /// TitleBarWatcher spans the window, never hit by a click, watches the double clicks of its
    /// window, and where the window lays its traffic lights.
    final class TitleBarWatcher: NSView {
        var stripHeight: CGFloat = 0
        var controls: [CGRect] = []
        var onTrafficLights: (CGFloat) -> Void = { _ in }
        private var monitor: Any?
        private var observers: [any NSObjectProtocol] = []
        private var reportedInset: CGFloat?

        isolated deinit {
            stopWatching()
        }

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopWatching()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
                return event
            }
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
            ]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reportTrafficLights() }
                }
            }
            reportTrafficLights()
        }

        func stopWatching() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        /// reportTrafficLights tells where a title past the traffic lights may start, once it moved;
        /// out of the update of the views, which it changes.
        private func reportTrafficLights() {
            guard let window else { return }
            let maxX = window.standardWindowButton(.zoomButton).map { $0.convert($0.bounds, to: nil).maxX }
            let inset = TrafficLights.inset(zoomButtonMaxX: maxX, isFullScreen: window.styleMask.contains(.fullScreen))
            guard inset != reportedInset else { return }
            reportedInset = inset
            let report = onTrafficLights
            Task { @MainActor in report(inset) }
        }

        private func handle(_ event: NSEvent) {
            guard event.clickCount == 2, let window, event.window === window else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard TitleBarClick.isOnTitleBar(point, stripHeight: stripHeight, controls: controls),
                !Self.isTaken(at: event.locationInWindow, in: window)
            else { return }
            switch TitleBarAction.current() {
            case .zoom: window.zoom(nil)
            case .minimize: window.miniaturize(nil)
            case .none: break
            }
        }

        /// isTaken says a view of AppKit under the click answers it itself: a control such as a
        /// traffic light, a text being edited, or the title bar of AppKit, which zooms on its own.
        static func isTaken(at location: NSPoint, in window: NSWindow) -> Bool {
            guard let frame = window.contentView?.superview else { return false }
            var view = frame.hitTest(frame.convert(location, from: nil))
            while let current = view {
                if current is NSControl || current is NSText
                    || String(describing: type(of: current)).hasPrefix("NSTitlebar")
                {
                    return true
                }
                view = current.superview
            }
            return false
        }
    }
#endif
