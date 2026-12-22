import AppKit
import ServiceSetup
import UniformTypeIdentifiers

/// ScratchDrag drags files from another app over the window of a scratch instance, from inside the
/// app: the drag goes where AppKit would hand it at the point, through the calls AppKit makes, and
/// the pointer of the user never moves. Points are in the window, from its top left corner. A drag
/// that does not drop stays over the window, for a capture to show it, until another drag or a drop.
@MainActor
enum ScratchDrag {
    /// The drag hovering the window, and what it hovers.
    private static var hovering: (info: ScratchDraggingInfo, destination: any NSDraggingDestination)?
    /// The number of the last drag, which AppKit gives each drag.
    private static var sequence = 0

    /// Drags the files the arguments name after a point of window, from its top left corner, over
    /// that point, and drops them there when drop says so; returns what took the drag.
    static func drag(_ arguments: [String], in window: NSWindow, drop: Bool) throws -> String {
        guard arguments.count > 2, let left = Double(arguments[0]), let top = Double(arguments[1]) else {
            throw ScratchError("a point of the window, in points from its top left corner, then files")
        }
        let files = arguments.dropFirst(2).map { URL(fileURLWithPath: $0) as NSURL }
        return try drag(files, of: .fileURL, at: CGPoint(x: left, y: top), in: window, drop: drop)
    }

    /// Drags items, of a kind, over point of window, and drops them there when drop says so.
    static func drag(
        _ items: [any NSPasteboardWriting], of kind: NSPasteboard.PasteboardType, at point: CGPoint,
        in window: NSWindow, drop: Bool
    ) throws -> String {
        end()
        let location = ScratchInstance.eventLocation(of: point, inWindowOfHeight: window.frame.height)
        let destination: any NSDraggingDestination = try destination(at: location, in: window, types: [kind])
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.hubloo.scratch.drag.\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
        sequence += 1
        let info = ScratchDraggingInfo(pasteboard: pasteboard, location: location, window: window, sequence: sequence)
        let entered = destination.draggingEntered?(info) ?? []
        let operation = destination.draggingUpdated?(info) ?? entered
        let name = String(describing: type(of: destination))
        guard drop else {
            hovering = (info, destination)
            return "\(name) proposes \(operation.isEmpty ? "nothing" : "a drop")"
        }
        defer {
            destination.draggingEnded?(info)
            pasteboard.releaseGlobally()
        }
        guard !operation.isEmpty, destination.prepareForDragOperation?(info) ?? true,
            destination.performDragOperation?(info) ?? false
        else {
            destination.draggingExited?(info)
            throw ScratchError("\(name) refused the drop")
        }
        destination.concludeDragOperation?(info)
        return "\(name) took the drop"
    }

    /// Ends the drag hovering the window, as it leaves it.
    static func end() {
        guard let (info, destination) = hovering else { return }
        hovering = nil
        destination.draggingExited?(info)
        destination.draggingEnded?(info)
        info.draggingPasteboard.releaseGlobally()
    }

    /// Where a drag of types at location of window goes: the frontmost and deepest view under it
    /// that takes one of them, as AppKit finds it, whatever the view answers a click with; SwiftUI
    /// takes the drops of its views in views of AppKit that let the clicks through.
    private static func destination(
        at location: CGPoint, in window: NSWindow, types: [NSPasteboard.PasteboardType]
    ) throws -> NSView {
        guard let frame = window.contentView?.superview, let view = deepest(in: frame, at: location, types: types)
        else { throw ScratchError("no view under the point takes a drag of files") }
        return view
    }

    /// The deepest view of view under location, in the window, that takes one of types, the
    /// subviews in front first.
    private static func deepest(in view: NSView, at location: CGPoint, types: [NSPasteboard.PasteboardType])
        -> NSView?
    {
        guard !view.isHidden, view.alphaValue > 0, view.bounds.contains(view.convert(location, from: nil)) else {
            return nil
        }
        for subview in view.subviews.reversed() {
            if let found = deepest(in: subview, at: location, types: types) { return found }
        }
        return takes(view, types) ? view : nil
    }

    /// Whether view takes a drag of types: it registered one of them, or a type they conform to.
    private static func takes(_ view: NSView, _ types: [NSPasteboard.PasteboardType]) -> Bool {
        view.registeredDraggedTypes.contains { registered in
            types.contains { type in
                guard type != registered else { return true }
                guard let dragged = UTType(type.rawValue), let taken = UTType(registered.rawValue) else { return false }
                return dragged.conforms(to: taken)
            }
        }
    }
}

/// ScratchDraggingInfo is a drag from another app carrying a pasteboard of files, as AppKit hands it
/// to the view it hovers: the Finder lets a drag of files be copied, linked or moved.
final class ScratchDraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow?
    let draggingSequenceNumber: Int
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    @MainActor
    init(pasteboard: NSPasteboard, location: NSPoint, window: NSWindow, sequence: Int) {
        draggingPasteboard = pasteboard
        draggingLocation = location
        draggingDestinationWindow = window
        draggingSequenceNumber = sequence
        numberOfValidItemsForDrop = pasteboard.pasteboardItems?.count ?? 1
    }

    var draggingSourceOperationMask: NSDragOperation { [.copy, .link, .generic, .move] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    func slideDraggedImage(to screenPoint: NSPoint) {}

    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}

    func resetSpringLoading() {}
}
