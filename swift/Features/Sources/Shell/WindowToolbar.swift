import SwiftUI

#if os(macOS)
    import AppKit

    /// WindowToolbar gives its window the empty unified toolbar of AppKit: the title bar becomes a
    /// row as high as Size.titleBar, with the traffic lights centred in it, which AppKit lays out
    /// itself as the window resizes, fills the screen or leaves it. The content draws the row under
    /// the toolbar, which holds no item, so every click goes through to the content.
    struct WindowToolbar: NSViewRepresentable {
        func makeNSView(context: Context) -> ToolbarInstaller {
            ToolbarInstaller()
        }

        func updateNSView(_ view: ToolbarInstaller, context: Context) {}
    }

    /// ToolbarInstaller installs the toolbar as soon as it lies in a window, and is never hit by a
    /// click.
    final class ToolbarInstaller: NSView {
        /// identifier names the toolbar of the main window.
        static let identifier = NSToolbar.Identifier("com.hubloo.window.header")

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { Self.install(in: window) }
        }

        /// install gives window the empty unified toolbar, unless it holds a toolbar already, whose
        /// items stay.
        static func install(in window: NSWindow) {
            if window.toolbar == nil {
                let toolbar = NSToolbar(identifier: identifier)
                // Without labels, the row keeps the height of a unified toolbar.
                toolbar.displayMode = .iconOnly
                toolbar.allowsUserCustomization = false
                window.toolbar = toolbar
            }
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
        }
    }
#endif
