import Observation
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// WindowRoom is the room the screen leaves the window: how wide its content may grow, and the way
/// to widen it when chats side by side need more than it has.
@MainActor @Observable
final class WindowRoom {
    /// screenWidth is the widest the content of the window may be on its screen, nil until the window
    /// lies on one.
    private(set) var screenWidth: CGFloat?

    #if os(macOS)
        /// window is the window the room measures, which WindowRoomReader gives it.
        @ObservationIgnored weak var window: NSWindow? {
            didSet { measure() }
        }
    #endif

    /// minimumWidth is the narrowest the window lets its content be: required, within its screen.
    func minimumWidth(_ required: CGFloat) -> CGFloat {
        min(required, screenWidth ?? required)
    }

    /// fits says the screen holds content of the given width.
    func fits(_ width: CGFloat) -> Bool {
        width <= (screenWidth ?? .infinity)
    }

    /// widen makes the content of the window at least width wide, as far as its screen allows: the
    /// window grows to the right, and moves to the left where the screen ends. A window in full
    /// screen keeps its size.
    func widen(toAtLeast width: CGFloat) {
        #if os(macOS)
            guard let window, !window.styleMask.contains(.fullScreen), let screen = window.screen else { return }
            let chrome = window.frame.width - window.contentRect(forFrameRect: window.frame).width
            let frame = Self.widened(window.frame, toContent: width, chrome: chrome, within: screen.visibleFrame)
            if frame != window.frame { window.setFrame(frame, display: true) }
        #endif
    }

    /// widened is frame grown so its content, chrome narrower, is at least width wide, within
    /// visible: to the right, then to the left where visible ends; frame as it is when it is wide
    /// enough.
    nonisolated static func widened(_ frame: CGRect, toContent width: CGFloat, chrome: CGFloat, within visible: CGRect)
        -> CGRect
    {
        guard frame.width - chrome < width else { return frame }
        var widened = frame
        widened.size.width = max(min(width + chrome, visible.width), frame.width)
        widened.origin.x = max(min(frame.origin.x, visible.maxX - widened.width), visible.minX)
        return widened
    }

    /// measure reads the room the screen of the window leaves.
    func measure() {
        #if os(macOS)
            guard let window, let screen = window.screen else { return }
            let chrome = window.frame.width - window.contentRect(forFrameRect: window.frame).width
            let width = window.styleMask.contains(.fullScreen) ? screen.frame.width : screen.visibleFrame.width - chrome
            if screenWidth != width { screenWidth = width }
        #endif
    }
}

#if os(macOS)
    /// WindowRoomReader gives a WindowRoom the window it lies in, and measures the room again as the
    /// window changes screen, the screens change, or the window enters or leaves full screen. It
    /// draws nothing and is never hit by a click.
    struct WindowRoomReader: NSViewRepresentable {
        let room: WindowRoom

        func makeNSView(context: Context) -> RoomView {
            let view = RoomView()
            view.room = room
            return view
        }

        func updateNSView(_ view: RoomView, context: Context) {
            view.room = room
        }

        /// RoomView follows its window for its WindowRoom.
        final class RoomView: NSView {
            weak var room: WindowRoom?
            private static let notifications: [(Notification.Name, Bool)] = [
                (NSWindow.didChangeScreenNotification, true), (NSWindow.didEnterFullScreenNotification, true),
                (NSWindow.didExitFullScreenNotification, true),
                (NSApplication.didChangeScreenParametersNotification, false),
            ]
            // Read by the deinit, which runs on no actor.
            nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []

            deinit {
                observers.forEach(NotificationCenter.default.removeObserver)
            }

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func viewWillMove(toWindow newWindow: NSWindow?) {
                super.viewWillMove(toWindow: newWindow)
                observers.forEach(NotificationCenter.default.removeObserver)
                observers = []
            }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard let window else { return }
                observers = Self.notifications.map { name, ofWindow in
                    NotificationCenter.default.addObserver(
                        forName: name, object: ofWindow ? window : nil, queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.room?.measure() }
                    }
                }
                room?.window = window
            }
        }
    }
#endif
