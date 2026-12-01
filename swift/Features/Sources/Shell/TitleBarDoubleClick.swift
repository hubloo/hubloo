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

        func makeNSView(context: Context) -> TitleBarWatcher {
            TitleBarWatcher()
        }

        func updateNSView(_ view: TitleBarWatcher, context: Context) {
            view.stripHeight = stripHeight
            view.controls = controls
        }

        static func dismantleNSView(_ view: TitleBarWatcher, coordinator: ()) {
            view.stopWatching()
        }
    }

    /// TitleBarWatcher spans the window, never hit by a click, and watches the double clicks of its
    /// window while it lies in one that is open.
    final class TitleBarWatcher: NSView {
        var stripHeight: CGFloat = 0
        var controls: [CGRect] = []
        /// preferences holds the choice of the user for a double click on a title bar.
        var preferences: UserDefaults = .standard
        // Read by the deinit, which runs on no actor: an isolated deinit run inline aborts the Swift
        // runtime when an autorelease pool frees the view at the end of a job of the main actor.
        nonisolated(unsafe) private var monitor: Any?

        /// isWatching says the watcher holds its monitor of the clicks of the app.
        var isWatching: Bool { monitor != nil }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            stopWatching()
            guard let window else { return }
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            // A closed window may be shown again, with the keyboard or behind another window: the
            // watcher starts again as it takes the keyboard or comes into view.
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: window)
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidBecomeKey), name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidChangeOcclusionState),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
            startWatching()
        }

        func stopWatching() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func startWatching() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
                return event
            }
        }

        @objc private func windowWillClose(_ notification: Notification) {
            stopWatching()
        }

        @objc private func windowDidBecomeKey(_ notification: Notification) {
            startWatching()
        }

        @objc private func windowDidChangeOcclusionState(_ notification: Notification) {
            guard let window, window.isVisible, window.occlusionState.contains(.visible) else { return }
            startWatching()
        }

        func handle(_ event: NSEvent) {
            guard event.clickCount == 2, let window, event.window === window else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard TitleBarClick.isOnTitleBar(point, stripHeight: stripHeight, controls: controls),
                !Self.isTaken(at: event.locationInWindow, in: window)
            else { return }
            switch TitleBarAction.current(preferences) {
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
