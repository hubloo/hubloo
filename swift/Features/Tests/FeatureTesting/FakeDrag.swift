#if canImport(AppKit)
    import AppKit
    import UniformTypeIdentifiers

    /// FakeDrag is a drag within the app over a window of a harness, told to the views under it through
    /// the calls AppKit makes: no session of AppKit runs, so nothing shows on a screen and the pointer
    /// of the user never moves. Points are in the window, from its top left corner.
    @MainActor
    public final class FakeDrag: NSObject {
        private let info: FakeDraggingInfo
        private let window: NSWindow
        /// The types a view that takes the drag registers: its own, or those SwiftUI registers for any
        /// type of an app.
        private let takes: Set<NSPasteboard.PasteboardType>
        /// The view the drag hovers, among those that take its type.
        private var destination: NSView?

        /// A drag of value under type, a type of the app, over window.
        public init(_ value: String, type: String, over window: NSWindow) {
            self.window = window
            takes = Set([type, UTType.data.identifier, UTType.item.identifier].map { NSPasteboard.PasteboardType($0) })
            info = FakeDraggingInfo(value, type: type, window: window)
        }

        /// Moves the drag to point, and returns what a drop there does.
        @discardableResult
        public func hover(_ point: CGPoint) -> NSDragOperation {
            let height = window.contentView?.bounds.height ?? 0
            info.draggingLocation = NSPoint(x: point.x, y: height - point.y)
            let next = window.contentView.flatMap { deepest(in: $0) }
            if next !== destination {
                destination?.draggingExited(info)
                destination = next
                _ = next?.draggingEntered(info)
            }
            return next?.draggingUpdated(info) ?? []
        }

        /// Drops where the drag last was, and returns whether a view took it.
        @discardableResult
        public func drop() -> Bool {
            defer { end() }
            guard let destination, destination.prepareForDragOperation(info) else { return false }
            guard destination.performDragOperation(info) else { return false }
            destination.concludeDragOperation(info)
            return true
        }

        /// Gives the drag up, as Escape does.
        public func cancel() {
            destination?.draggingExited(info)
            end()
        }

        private func end() {
            destination?.draggingEnded(info)
            destination = nil
            info.draggingPasteboard.releaseGlobally()
        }

        /// The frontmost and deepest view under the drag that takes its type, as AppKit finds it.
        private func deepest(in view: NSView) -> NSView? {
            guard !view.isHidden, view.bounds.contains(view.convert(info.draggingLocation, from: nil)) else {
                return nil
            }
            for subview in view.subviews.reversed() {
                if let found = deepest(in: subview) { return found }
            }
            return view.registeredDraggedTypes.contains { takes.contains($0) } ? view : nil
        }
    }

    /// FakeDraggingInfo is what AppKit tells a view of the drag over it. Whoever makes one releases its
    /// pasteboard.
    public final class FakeDraggingInfo: NSObject, NSDraggingInfo {
        public let draggingPasteboard: NSPasteboard
        public let draggingDestinationWindow: NSWindow?
        public let draggingSource: Any?
        public var draggingLocation = NSPoint.zero
        public var draggingFormation = NSDraggingFormation.default
        public var animatesToDestination = false
        public var numberOfValidItemsForDrop = 1

        /// A drag of value under type, over window, begun by source.
        @MainActor
        public init(_ value: String, type: String, window: NSWindow?, source: Any? = nil) {
            draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("com.hubloo.tests.\(UUID().uuidString)"))
            draggingPasteboard.clearContents()
            draggingPasteboard.setString(value, forType: NSPasteboard.PasteboardType(type))
            draggingDestinationWindow = window
            draggingSource = source
        }

        public var draggingSourceOperationMask: NSDragOperation { [.copy, .generic, .move] }
        public var draggedImageLocation: NSPoint { draggingLocation }
        public var draggedImage: NSImage? { nil }
        public var draggingSequenceNumber: Int { 1 }
        public var springLoadingHighlight: NSSpringLoadingHighlight { .none }

        public func slideDraggedImage(to screenPoint: NSPoint) {}

        public func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}

        public func resetSpringLoading() {}
    }
#endif
