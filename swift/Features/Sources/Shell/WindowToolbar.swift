import SwiftUI

#if os(macOS)
    import AppKit

    /// WindowToolbar gives its window the empty unified toolbar of AppKit: the title bar becomes a
    /// row as high as Size.titleBar, with the traffic lights centred in it, which AppKit lays out
    /// itself as the window resizes, fills the screen or leaves it. The content draws the row under
    /// the toolbar, which holds no item, so every click goes through to the content.
    ///
    /// In full screen the traffic lights hide, and AppKit would keep the toolbar as a band over the
    /// top of the screen, taking the clicks of the row: the toolbar hides while the window is in
    /// full screen, and fullScreen tells the content, which then lays the row from the edge.
    struct WindowToolbar: NSViewRepresentable {
        let fullScreen: (Bool) -> Void

        func makeNSView(context: Context) -> ToolbarInstaller {
            let view = ToolbarInstaller()
            view.fullScreenChanged = fullScreen
            return view
        }

        func updateNSView(_ view: ToolbarInstaller, context: Context) {
            view.fullScreenChanged = fullScreen
        }

        static func dismantleNSView(_ view: ToolbarInstaller, coordinator: ()) {
            view.stopWatching()
        }
    }

    /// ToolbarInstaller installs the toolbar as soon as it lies in a window and keeps it there: a
    /// toolbar removed, replaced by an empty one, hidden or given another style comes back, so the
    /// row never drops to the height of a bare title bar. It is never hit by a click.
    final class ToolbarInstaller: NSView {
        /// identifier names the toolbar of the main window.
        static let identifier = NSToolbar.Identifier("com.hubloo.window.header")

        /// fullScreenChanged receives whether the window is in full screen, as it enters and leaves
        /// it.
        var fullScreenChanged: (Bool) -> Void = { _ in }
        /// toldFullScreen is what fullScreenChanged last received: the content starts out of full
        /// screen.
        private var toldFullScreen = false
        /// isEnsuring says the installer changes the toolbar itself, which its observers leave be.
        private var isEnsuring = false
        /// watchedWindow is the window whose toolbar and full screen the installer follows.
        private weak var watchedWindow: NSWindow?
        /// watchedToolbar is the toolbar whose visibility the installer follows.
        private weak var watchedToolbar: NSToolbar?
        /// windowNotifications are those after which the window may have entered or left full
        /// screen. Each one reads the style of the window again rather than trust the one before: a
        /// move into full screen may fail after it said it would happen.
        private static let windowNotifications = [
            NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification,
            NSWindow.didResizeNotification,
        ]
        // Read by the deinit, which runs on no actor, as the monitor of the title bar watcher is.
        nonisolated(unsafe) private var observations: [NSKeyValueObservation] = []
        nonisolated(unsafe) private var visibility: NSKeyValueObservation?

        deinit {
            observations.forEach { $0.invalidate() }
            visibility?.invalidate()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            stopWatching()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            watchedWindow = window
            for name in Self.windowNotifications {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(windowChanged), name: name, object: window)
            }
            // The toolbar of a window and its style tell their changes, whoever makes them.
            observations = [
                window.observe(\.toolbar) { [weak self] window, _ in
                    MainActor.assumeIsolated { self?.toolbarChanged(in: window) }
                },
                window.observe(\.toolbarStyle) { [weak self] window, _ in
                    MainActor.assumeIsolated { self?.toolbarChanged(in: window) }
                },
            ]
            followFullScreen(in: window)
        }

        /// stopWatching lets go of the window: its notifications and its toolbar.
        func stopWatching() {
            if let window = watchedWindow {
                for name in Self.windowNotifications {
                    NotificationCenter.default.removeObserver(self, name: name, object: window)
                }
            }
            watchedWindow = nil
            observations.forEach { $0.invalidate() }
            observations = []
            visibility?.invalidate()
            visibility = nil
            watchedToolbar = nil
        }

        @objc private func windowChanged(_ notification: Notification) {
            guard let window else { return }
            followFullScreen(in: window)
        }

        /// followFullScreen shows or hides the toolbar as the style of window says it is in full
        /// screen or not, and tells the content when that changes.
        private func followFullScreen(in window: NSWindow) {
            ensure(in: window)
            let fullScreen = Self.isFullScreen(window)
            guard fullScreen != toldFullScreen else { return }
            toldFullScreen = fullScreen
            // Told out of the update of the views, which may be laying the installer out.
            Task { [weak self] in self?.fullScreenChanged(fullScreen) }
        }

        private static func isFullScreen(_ window: NSWindow) -> Bool {
            window.styleMask.contains(.fullScreen)
        }

        private func toolbarChanged(in window: NSWindow) {
            guard !isEnsuring else { return }
            ensure(in: window)
        }

        /// ensure gives window the empty unified toolbar, shown but in full screen. A toolbar that
        /// holds items is another's, which keeps them: only its style and its visibility follow.
        private func ensure(in window: NSWindow) {
            isEnsuring = true
            defer { isEnsuring = false }
            if window.toolbar.map(Self.isReplaceable) ?? true {
                window.toolbar = Self.makeToolbar()
            }
            if window.toolbarStyle != .unified { window.toolbarStyle = .unified }
            window.titlebarSeparatorStyle = .none
            guard let toolbar = window.toolbar else { return }
            let fullScreen = Self.isFullScreen(window)
            if toolbar.isVisible == fullScreen { toolbar.isVisible = !fullScreen }
            watchVisibility(of: toolbar, in: window)
        }

        /// watchVisibility follows whether toolbar shows, which the Mac lets the user change from the
        /// menu of the title bar.
        private func watchVisibility(of toolbar: NSToolbar, in window: NSWindow) {
            guard watchedToolbar !== toolbar else { return }
            visibility?.invalidate()
            watchedToolbar = toolbar
            visibility = toolbar.observe(\.isVisible) { [weak self, weak window] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.toolbarChanged(in: window)
                }
            }
        }

        /// isReplaceable says toolbar may give way to the toolbar of the window: it holds no item and
        /// is not already that toolbar.
        private static func isReplaceable(_ toolbar: NSToolbar) -> Bool {
            toolbar.identifier != identifier && toolbar.items.isEmpty
        }

        private static func makeToolbar() -> NSToolbar {
            let toolbar = NSToolbar(identifier: identifier)
            // Without labels, the row keeps the height of a unified toolbar.
            toolbar.displayMode = .iconOnly
            toolbar.allowsUserCustomization = false
            return toolbar
        }
    }
#endif
