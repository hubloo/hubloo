#if canImport(AppKit)
    import AppKit
    import DesignSystem
    import SwiftUI

    /// FileDropArea takes the files and the images dragged from another app over the view it lies
    /// over, while isEnabled: hovers hears whether such a drag hovers it, take gets what a drop
    /// brings. It is a view of AppKit laid over the others, which AppKit hands a drag before the
    /// views under it: a drop view of SwiftUI under it, whatever types it takes, would take the drag
    /// and refuse it, and the text of a composer would write the path of the file. It lets the
    /// clicks, the pointer and VoiceOver through.
    public struct FileDropArea: NSViewRepresentable {
        let isEnabled: Bool
        let hovers: @MainActor (Bool) -> Void
        let take: @MainActor (DroppedFiles) -> Void

        public init(
            isEnabled: Bool, hovers: @escaping @MainActor (Bool) -> Void,
            take: @escaping @MainActor (DroppedFiles) -> Void
        ) {
            self.isEnabled = isEnabled
            self.hovers = hovers
            self.take = take
        }

        public func makeNSView(context: Context) -> FileDropView {
            FileDropView()
        }

        public func updateNSView(_ view: FileDropView, context: Context) {
            view.hovers = hovers
            view.take = take
            view.isEnabled = isEnabled
        }

        public static func dismantleNSView(_ view: FileDropView, coordinator: ()) {
            // A drag hovering the view as it leaves hovers nothing any more.
            view.isEnabled = false
        }
    }

    /// FileDropView is the view of a FileDropArea.
    public final class FileDropView: NSView {
        var hovers: @MainActor (Bool) -> Void = { _ in }
        var take: @MainActor (DroppedFiles) -> Void = { _ in }
        /// isEnabled registers the view for the drags of files and images, or takes it out of them.
        var isEnabled = false {
            didSet {
                guard isEnabled != oldValue else { return }
                if isEnabled {
                    registerForDraggedTypes(ComposerImageTypes.all)
                } else {
                    unregisterDraggedTypes()
                    hover(false)
                }
            }
        }
        /// isHovered says a drag the view takes hovers it, as hovers last heard.
        private var isHovered = false

        override public func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override public func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            operation(for: sender)
        }

        override public func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            operation(for: sender)
        }

        override public func draggingExited(_ sender: (any NSDraggingInfo)?) {
            hover(false)
        }

        override public func draggingEnded(_ sender: any NSDraggingInfo) {
            hover(false)
        }

        override public func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            hover(false)
            guard isEnabled, let files = DroppedFiles.read(sender.draggingPasteboard) else { return false }
            take(files)
            return true
        }

        /// What a drop of drag does: a copy of the files or images it brings, nothing otherwise.
        private func operation(for drag: any NSDraggingInfo) -> NSDragOperation {
            let takes = isEnabled && DroppedFiles.holds(drag.draggingPasteboard)
            hover(takes)
            return takes ? .copy : []
        }

        /// Tells hovers whether a drag the view takes hovers it, once per change: AppKit sends a drag
        /// that leaves both an exit and an end.
        private func hover(_ hovering: Bool) {
            guard hovering != isHovered else { return }
            isHovered = hovering
            hovers(hovering)
        }
    }
#endif
