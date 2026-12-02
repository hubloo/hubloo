import AppKit
import DesignSystem
import FeatureTesting
import Kit
import XCTest

@testable import Chat

/// The events of the reader as AppKit delivers them to the window of the harness: a press, a drag,
/// a secondary click, a key.
extension ChatHarness {
    /// The address of the link that closes sessionEndingWithALink.
    static let linkAddress = "https://example.com/hubloo"

    /// A short session whose last answer holds a link.
    static func sessionEndingWithALink() -> (Hubloo_V1_Session, [Hubloo_V1_Item]) {
        let synthetic = SyntheticSession(id: "ses_link", itemCount: 40)
        var items = synthetic.items.filter { $0.agentID.isEmpty }
        var item = Hubloo_V1_Item()
        item.id = "itm_link"
        item.sessionID = synthetic.session.id
        item.position = (items.last?.position ?? 0) + 1
        item.agentText = .with { $0.text = "Tout est sur [le site du projet](\(linkAddress)), à lire." }
        items.append(item)
        return (synthetic.session, items)
    }

    /// The middle of the link of the conversation, in the document.
    func linkPoint() throws -> CGPoint? {
        let document = try XCTUnwrap(document)
        let controller = try XCTUnwrap(controller)
        for (index, id) in document.ids.enumerated() {
            guard let laid = controller.selectionLayout(of: id) else { continue }
            for (block, origin) in laid.texts {
                var found: NSRange?
                let whole = NSRange(location: 0, length: block.length)
                block.text.enumerateAttribute(.link, in: whole) { value, range, stop in
                    if value != nil {
                        found = range
                        stop.pointee = true
                    }
                }
                guard let found, let rect = block.rects(for: found).first else { continue }
                let left = max(0, ((document.bounds.width - laid.width) / 2).rounded(.down))
                return CGPoint(
                    x: left + origin.x + rect.midX, y: document.offsets[index] + origin.y + rect.midY)
            }
        }
        return nil
    }

    /// A press of the primary button at a point of the document, dragged to another point when
    /// given, then lifted: the view under the point takes the press, and the events after it come
    /// from the window as the view follows the press, as AppKit delivers them. The window of the
    /// harness is never key, so the press goes to the view rather than through the window, which
    /// would take it to make itself key.
    func press(at point: CGPoint, to end: CGPoint?) {
        guard let window = window as? HarnessWindow, let document else { return }
        let start = document.convert(point, to: nil)
        let lift = document.convert(end ?? point, to: nil)
        guard let down = mouse(.leftMouseDown, at: start, in: window),
            let drag = mouse(.leftMouseDragged, at: lift, in: window),
            let lifted = mouse(.leftMouseUp, at: lift, in: window),
            let view = view(at: start, in: window)
        else { return }
        window.followingEvents = (end != nil ? [drag] : []) + [lifted]
        view.mouseDown(with: down)
        window.followingEvents = []
        settle(frames: 2)
    }

    /// The menu a secondary click at a point of the document shows: that of the view under it, or
    /// of the first view around it that has one, as AppKit looks for it.
    func menu(at point: CGPoint) throws -> NSMenu? {
        let window = try XCTUnwrap(window)
        let document = try XCTUnwrap(document)
        let location = document.convert(point, to: nil)
        let event = try XCTUnwrap(mouse(.rightMouseDown, at: location, in: window))
        var view = view(at: location, in: window)
        while let current = view {
            if let menu = current.menu(for: event) { return menu }
            if current === document { return nil }
            view = current.superview
        }
        return nil
    }

    /// A press of Escape, by its code, for the window.
    func escape(_ code: UInt16 = TranscriptDocument.escapeKey) throws -> NSEvent {
        let window = try XCTUnwrap(window)
        return try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: code))
    }

    /// The deepest view under a point of the window.
    private func view(at location: CGPoint, in window: NSWindow) -> NSView? {
        guard let content = window.contentView else { return nil }
        let frame = content.superview.map { $0.convert(location, from: nil) } ?? location
        return content.hitTest(frame)
    }

    private func mouse(_ type: NSEvent.EventType, at location: CGPoint, in window: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1)
    }
}

/// HarnessWindow is the window of a chat harness: a view that follows a press reads the events the
/// harness made for it from the window itself, before anything in the queue of the app. An event
/// posted to that queue may come back with another location in the window on a busy machine, a
/// mouse up moved by thousands of points, which took a click off the link it was made on. A view
/// that asks for more than the harness made never waits for the queue, which nothing fills in a
/// test: it is given the lift of the press, or nothing, and the test goes on.
final class HarnessWindow: OffscreenWindow {
    /// The events of the press in progress, in their order.
    var followingEvents: [NSEvent] = []
    /// Where the last event given stood, for the lift that ends a press the harness made no more of.
    private var lastLocation = CGPoint.zero

    override func nextEvent(matching mask: NSEvent.EventTypeMask) -> NSEvent? {
        if let index = followingEvents.firstIndex(where: { mask.contains(NSEvent.EventTypeMask(type: $0.type)) }) {
            let event = followingEvents.remove(at: index)
            lastLocation = event.locationInWindow
            return event
        }
        guard mask.contains(.leftMouseUp) else { return nil }
        return NSEvent.mouseEvent(
            with: .leftMouseUp, location: lastLocation, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 0)
    }
}
