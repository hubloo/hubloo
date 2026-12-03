#if canImport(AppKit)
    import AppKit

    /// OffscreenWindow is the window of a harness: borderless, taking no click, and standing far off
    /// every screen whatever moves it. AppKit puts a window it orders in back on a screen, and the
    /// content of SwiftUI sizes its window: each frame it is given keeps its size and takes the origin
    /// off the screens again, so that no window of a test ever shows on the screen of the user, even
    /// one a test that hangs leaves open.
    @MainActor
    open class OffscreenWindow: NSWindow {
        /// How far off the screens the windows stand, beyond the farthest edge of any of them.
        public static let margin: CGFloat = 100_000

        /// Where every window of a harness stands: below and to the left of all the screens.
        public static var origin: CGPoint {
            let screens = NSScreen.screens.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            let union = screens.isNull ? CGRect.zero : screens
            return CGPoint(x: union.minX - margin, y: union.minY - margin)
        }

        /// A window of the given size off every screen.
        public init(size: CGSize) {
            super.init(
                contentRect: CGRect(origin: Self.origin, size: size), styleMask: [.borderless], backing: .buffered,
                defer: false)
            isReleasedWhenClosed = false
            ignoresMouseEvents = true
            // AppKit animates a window it orders in or out on a thread of the user-interactive pool,
            // which for a window off every screen never ends: each harness left a thread parked, until
            // the work of that pool, as the drawings of the bands of the conversation, found none.
            animationBehavior = .none
        }

        public required init?(coder: NSCoder) { nil }

        /// Whether any part of the window stands on a screen.
        public var isOnAScreen: Bool {
            NSScreen.screens.contains { $0.frame.intersects(frame) }
        }

        override open func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
            NSRect(origin: Self.origin, size: frameRect.size)
        }

        override open func setFrame(_ frameRect: NSRect, display flag: Bool) {
            super.setFrame(NSRect(origin: Self.origin, size: frameRect.size), display: flag)
        }

        override open func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
            super.setFrame(NSRect(origin: Self.origin, size: frameRect.size), display: displayFlag, animate: false)
        }

        override open func setFrameOrigin(_ point: NSPoint) {
            super.setFrameOrigin(Self.origin)
        }

        override open func setFrameTopLeftPoint(_ point: NSPoint) {
            super.setFrameOrigin(Self.origin)
        }
    }
#endif
