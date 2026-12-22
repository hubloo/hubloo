import AppKit
import DesignSystem
import ServiceSetup

/// ScratchPointer clicks in the window of a scratch instance, and tells where a click acts, from
/// inside the app: the events never leave it, and the pointer of the user never moves. Points are in
/// the window, from its top left corner, as `dump` gives frames.
@MainActor
enum ScratchPointer {
    /// Clicks the primary button at point of window.
    ///
    /// A control of SwiftUI under the point is pressed through its accessibility, as VoiceOver
    /// presses it: SwiftUI takes a click only through the window, which, never key in a scratch
    /// instance, would take the click to make itself key. Any other view under the point takes the
    /// press and the release as AppKit gives them. The release waits in the queue of the app before
    /// the press: a view that follows the press in a loop of its own takes it from there, and one
    /// that does not gets it after, so no loop waits for a release that never comes.
    ///
    /// SwiftUI builds the elements of its views only once a client of accessibility asked the app
    /// something, which the harness does with the permission alone: without them, its window says it
    /// is key for the time of the click, and takes the events as the window in front does.
    ///
    /// A menu open over the point takes the click.
    static func click(at point: CGPoint, in front: NSWindow) throws {
        let place = ScratchInstance.eventLocation(of: point, inWindowOfHeight: front.frame.height)
        let window = menu(over: front, at: front.convertPoint(toScreen: place)) ?? front
        let location = window.convertPoint(fromScreen: front.convertPoint(toScreen: place))
        guard let content = window.contentView else { throw ScratchError("the window has no content") }
        let hit = content.superview.map { $0.convert(location, from: nil) } ?? location
        guard let view = content.hitTest(hit) else { throw ScratchError("nothing of the window is at \(point)") }
        // Without the permission, everything but a row of the conversation takes the events the window
        // gives, as from the user.
        if !isInRow(view), !ScratchElement.hasElements(under: content) || hostingView(around: view) == nil {
            return try clickAsKey(at: location, in: window)
        }
        if let hosting = hostingView(around: view) {
            let screen = window.convertPoint(toScreen: location)
            let controls = ScratchElement.controls(under: hosting).filter { $0.frame.contains(screen) }
            if let control = controls.min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
                try ScratchElement.press(control.element)
                return
            }
            // A view of AppKit inside SwiftUI, as the field of the composer, takes the events itself.
            let isSwiftUI = view === hosting || String(reflecting: type(of: view)).hasPrefix("SwiftUI.")
            if isSwiftUI, !ScratchElement.hasElements(under: hosting) {
                return try clickAsKey(at: location, in: window)
            }
        }
        guard let press = mouse(.leftMouseDown, at: location, in: window),
            let release = mouse(.leftMouseUp, at: location, in: window)
        else { throw ScratchError("could not make the events of a click") }
        NSApp.postEvent(release, atStart: true)
        view.mouseDown(with: press)
        // A view that did not follow the press left the release in the queue.
        if let left = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            view.mouseUp(with: left)
        }
    }

    /// Whether view stands in a row of the conversation, which takes its clicks itself.
    private static func isInRow(_ view: NSView) -> Bool {
        sequence(first: view, next: \.superview).contains { $0 is RowCanvas }
    }

    /// The menu or the popover of front, or of one of its own, over point of the screen.
    private static func menu(over front: NSWindow, at point: CGPoint) -> NSWindow? {
        for child in (front.childWindows ?? []).reversed() where child.isVisible {
            if let over = menu(over: child, at: point) { return over }
            if child.frame.contains(point), !child.ignoresMouseEvents { return child }
        }
        return nil
    }

    /// Sends a press and its release through window, which says it is key meanwhile.
    private static func clickAsKey(at location: CGPoint, in window: NSWindow) throws {
        guard let press = mouse(.leftMouseDown, at: location, in: window),
            let release = mouse(.leftMouseUp, at: location, in: window)
        else { throw ScratchError("could not make the events of a click") }
        ScratchWindow.keyWindow = window
        defer { ScratchWindow.keyWindow = nil }
        NSApp.postEvent(release, atStart: true)
        window.sendEvent(press)
        if let left = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            window.sendEvent(left)
        }
    }

    /// The nearest view of SwiftUI that holds view, if any: none for a row of the conversation, which
    /// takes its clicks itself, around a view of SwiftUI or not.
    private static func hostingView(around view: NSView) -> NSView? {
        var current: NSView? = view
        while let candidate = current {
            if candidate is RowCanvas { return nil }
            if String(describing: type(of: candidate)).hasPrefix("NSHostingView") { return candidate }
            current = candidate.superview
        }
        return nil
    }

    /// The places of the rows of the conversation in view that act on a click, and the views of their
    /// own the rows hold, one per line: its frame in the window, then what it is.
    static func hits(in window: NSWindow, conversation: NSScrollView) -> String {
        guard let document = conversation.documentView else { return "" }
        let visible = document.visibleRect
        let canvases = document.descendants(of: RowCanvas.self)
            .filter { !$0.isHiddenOrHasHiddenAncestor && document.convert($0.bounds, from: $0).intersects(visible) }
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
        var lines: [String] = []
        for (row, canvas) in canvases.enumerated() {
            lines.append("row \(row + 1) \(describe(canvas.convert(canvas.bounds, to: nil), in: window))")
            // The places of the layout of the row, converted as the canvas draws them, top down.
            let origin = canvas.contentOrigin
            for hit in canvas.rowLayout.hits {
                let frame = canvas.convert(hit.frame.offsetBy(dx: origin.x, dy: origin.y), to: nil)
                let state = hit.isExpanded.map { $0 ? " (open)" : " (closed)" } ?? ""
                lines.append("  hit \(describe(frame, in: window)) \(hit.label.debugDescription)\(state)")
            }
            for hosted in canvas.hostedViews where !hosted.isHidden {
                lines.append(
                    "  view \(describe(hosted.convert(hosted.bounds, to: nil), in: window)) \(type(of: hosted))")
                // The controls of SwiftUI in the view, once accessibility woke them.
                for control in ScratchElement.controls(under: hosted) {
                    let frame = window.convertFromScreen(control.frame)
                    lines.append("    \(control.role) \(describe(frame, in: window)) \(control.label.debugDescription)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// A frame of the window as the harness reads it: from the top left corner, and its centre, where
    /// a click lands.
    private static func describe(_ frame: CGRect, in window: NSWindow) -> String {
        let top = window.frame.height - frame.maxY
        return "@\(Int(frame.minX)),\(Int(top)) \(Int(frame.width))x\(Int(frame.height))"
            + " centre \(Int(frame.midX)),\(Int(top + frame.height / 2))"
    }

    private static func mouse(_ type: NSEvent.EventType, at location: CGPoint, in window: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1)
    }
}
