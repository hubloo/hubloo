import DesignSystem
import FeatureCore
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// TitleBarAction is what a double click on the title bar of a window does, as the user chose it in
/// the settings of the Mac (Bureau et Dock).
public enum TitleBarAction: Equatable, Sendable {
    /// The window fills the screen but the menu bar and the Dock, and goes back on the next one:
    /// Maximize, Fill, or no choice at all.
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

    /// current is the choice of the user, in the preferences of the Mac, which read gives by key;
    /// the tests give their own rather than write the preferences.
    public static func current(
        _ read: (String) -> Any? = { UserDefaults.standard.object(forKey: $0) }
    ) -> TitleBarAction {
        from(
            action: read("AppleActionOnDoubleClick") as? String,
            miniaturizes: read("AppleMiniaturizeOnDoubleClick") as? Bool)
    }
}

/// WindowFill toggles a window between the frame it has and the room of its screen, the frame of
/// the screen without the menu bar and the Dock. It does not ask the window for its zoomed frame,
/// which a window of SwiftUI may draw from the size of its content.
public enum WindowFill {
    /// Toggle is the frame a double click gives the window, and the frame it keeps to go back to.
    public struct Toggle: Equatable, Sendable {
        public var frame: CGRect
        public var restore: CGRect?
    }

    /// toggle fills the screen from frame, keeping frame to go back to; from a window that already
    /// fills it, it goes back to restore, or, without one, to fallback centred on the screen. A
    /// frame to go back to that lies on none of screens, the frames of the screens there are now, as
    /// on a display since unplugged, is dropped.
    public static func toggle(
        frame: CGRect, screen: CGRect, restore: CGRect?, screens: [CGRect], fallback: CGSize
    ) -> Toggle {
        guard fills(frame, screen) else { return Toggle(frame: screen, restore: frame) }
        if let restore, !fills(restore, screen), screens.contains(where: { $0.intersects(restore) }) {
            return Toggle(frame: restore, restore: nil)
        }
        let size = CGSize(width: min(fallback.width, screen.width), height: min(fallback.height, screen.height))
        let origin = CGPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2)
        return Toggle(frame: CGRect(origin: origin, size: size).integral, restore: nil)
    }

    /// fills says frame covers screen, within a point, as a window AppKit placed may.
    static func fills(_ frame: CGRect, _ screen: CGRect) -> Bool {
        abs(frame.minX - screen.minX) <= 1 && abs(frame.minY - screen.minY) <= 1
            && abs(frame.maxX - screen.maxX) <= 1 && abs(frame.maxY - screen.maxY) <= 1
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
    /// window and takes only the double clicks it answers: the buttons, the fields and the drag of
    /// the window keep theirs.
    struct TitleBarDoubleClick: NSViewRepresentable {
        let stripHeight: CGFloat
        let controls: [CGRect]
        /// animates says the window may move as it fills the screen: the Animations setting is on
        /// and the Mac does not ask to reduce the motion.
        let animates: Bool

        func makeNSView(context: Context) -> TitleBarWatcher {
            TitleBarWatcher()
        }

        func updateNSView(_ view: TitleBarWatcher, context: Context) {
            view.stripHeight = stripHeight
            view.controls = controls
            view.animates = animates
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
        /// choice reads what the user chose for a double click on a title bar, read again at each
        /// one; the tests replace it rather than write the preferences of the Mac.
        var choice: () -> TitleBarAction = { TitleBarAction.current() }
        /// minimize puts the window in the Dock, which the tests replace.
        var minimize: (NSWindow) -> Void = { $0.miniaturize(nil) }
        /// animates says the window may move as it fills the screen.
        var animates = true
        /// restore is the frame the window had before a double click made it fill its screen, until
        /// the window is moved or resized otherwise.
        private var restore: CGRect?
        /// isFilling says the watcher itself moves the window, which keeps restore.
        private var isFilling = false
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
            NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: window)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: window)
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
            // A window moved or resized by the user after it filled the screen no longer goes back.
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidChangeFrame), name: NSWindow.didMoveNotification, object: window)
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidChangeFrame), name: NSWindow.didResizeNotification, object: window)
            startWatching()
        }

        func stopWatching() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func startWatching() {
            guard monitor == nil else { return }
            // A double click the watcher answers goes no further: neither the content nor a title
            // bar of AppKit answers it as well.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                let answered = MainActor.assumeIsolated { self?.handle(event) ?? false }
                return answered ? nil : event
            }
        }

        @objc private func windowWillClose(_ notification: Notification) {
            stopWatching()
        }

        @objc private func windowDidBecomeKey(_ notification: Notification) {
            startWatching()
        }

        @objc private func windowDidChangeFrame(_ notification: Notification) {
            if !isFilling { restore = nil }
        }

        @objc private func windowDidChangeOcclusionState(_ notification: Notification) {
            guard let window, window.isVisible, window.occlusionState.contains(.visible) else { return }
            startWatching()
        }

        /// handle answers a double click on the title bar as the Mac settings say, and reports
        /// whether it did: a click elsewhere, or a choice to do nothing, is left to the window.
        @discardableResult
        func handle(_ event: NSEvent) -> Bool {
            guard event.clickCount == 2, let window, event.window === window else { return false }
            // A window in full screen has no title bar to double click: its top is the content's.
            guard !window.styleMask.contains(.fullScreen) else { return false }
            let point = convert(event.locationInWindow, from: nil)
            guard TitleBarClick.isOnTitleBar(point, stripHeight: stripHeight, controls: controls),
                !Self.isTaken(at: event.locationInWindow, in: window)
            else { return false }
            switch choice() {
            case .zoom:
                fill(window)
            case .minimize:
                minimize(window)
            case .none:
                return false
            }
            return true
        }

        /// fill toggles window between its frame and the room of its screen.
        private func fill(_ window: NSWindow) {
            guard let screen = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
            let toggle = WindowFill.toggle(
                frame: window.frame, screen: screen, restore: restore, screens: NSScreen.screens.map(\.frame),
                fallback: CGSize(width: Size.windowWidth, height: Size.windowHeight))
            isFilling = true
            window.setFrame(toggle.frame, display: true, animate: animates && window.isVisible)
            isFilling = false
            restore = toggle.restore
        }

        /// isTaken says a view of AppKit under the click answers it itself: a control such as a
        /// traffic light, or a text being edited.
        static func isTaken(at location: NSPoint, in window: NSWindow) -> Bool {
            guard let frame = window.contentView?.superview else { return false }
            var view = frame.hitTest(frame.convert(location, from: nil))
            while let current = view {
                if current is NSControl || current is NSText { return true }
                view = current.superview
            }
            return false
        }
    }
#endif
