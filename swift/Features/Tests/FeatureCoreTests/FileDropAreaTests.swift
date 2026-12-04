#if canImport(AppKit)
    import AppKit
    import FeatureTesting
    import Foundation
    import Testing

    @testable import FeatureCore

    /// How the area over a new session takes a drag of files from another app: it says when one
    /// hovers it, takes what a drop brings, and lets everything else through.
    @MainActor
    @Suite struct FileDropAreaTests {
        /// A view of the area, enabled or not, recording what it hears and takes.
        @MainActor
        final class Area {
            let view = FileDropView()
            var hovers: [Bool] = []
            var taken: [DroppedFiles] = []

            init(isEnabled: Bool = true) {
                view.hovers = { [unowned self] in hovers.append($0) }
                view.take = { [unowned self] in taken.append($0) }
                view.isEnabled = isEnabled
            }
        }

        /// A pasteboard of its own holding files or a text, which the test releases when it ends.
        private static func pasteboard(files: [URL] = [], text: String? = nil) -> NSPasteboard {
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.hubloo.tests.\(UUID().uuidString)"))
            pasteboard.clearContents()
            if !files.isEmpty { pasteboard.writeObjects(files.map { $0 as NSURL }) }
            if let text { pasteboard.setString(text, forType: .string) }
            return pasteboard
        }

        @Test func aDragOfFilesIsToldOnceAsItComesAndOnceAsItLeaves() throws {
            let notes = try DroppedFilesTests.file(Data("notes".utf8), extension: "md")
            defer { DroppedFilesTests.remove(notes) }
            let pasteboard = Self.pasteboard(files: [notes])
            defer { pasteboard.releaseGlobally() }
            let area = Area()
            let drag = DraggingInfo(pasteboard)

            #expect(area.view.draggingEntered(drag) == .copy)
            #expect(area.view.draggingUpdated(drag) == .copy)
            #expect(area.hovers == [true])

            area.view.draggingExited(drag)
            area.view.draggingEnded(drag)
            #expect(area.hovers == [true, false], "an exit and an end tell one leave")
            #expect(area.taken.isEmpty)
        }

        @Test func aDropEndsTheHoverAndBringsItsFiles() throws {
            let notes = try DroppedFilesTests.file(Data("notes".utf8), extension: "md")
            defer { DroppedFilesTests.remove(notes) }
            let pasteboard = Self.pasteboard(files: [notes])
            defer { pasteboard.releaseGlobally() }
            let area = Area()
            let drag = DraggingInfo(pasteboard)

            _ = area.view.draggingEntered(drag)
            #expect(area.view.performDragOperation(drag))
            area.view.draggingEnded(drag)

            #expect(area.hovers == [true, false])
            #expect(area.taken == [DroppedFiles(others: [notes])])
        }

        @Test func aDragOfTextIsRefused() {
            let pasteboard = Self.pasteboard(text: "un texte")
            defer { pasteboard.releaseGlobally() }
            let area = Area()
            let drag = DraggingInfo(pasteboard)

            #expect(area.view.draggingEntered(drag).isEmpty)
            #expect(!area.view.performDragOperation(drag))
            #expect(area.hovers.isEmpty)
            #expect(area.taken.isEmpty)
        }

        @Test func aDisabledAreaTakesNoDragAndLetsTheClicksThrough() throws {
            let notes = try DroppedFilesTests.file(Data("notes".utf8), extension: "md")
            defer { DroppedFilesTests.remove(notes) }
            let pasteboard = Self.pasteboard(files: [notes])
            defer { pasteboard.releaseGlobally() }
            let area = Area(isEnabled: false)
            let drag = DraggingInfo(pasteboard)

            #expect(area.view.registeredDraggedTypes.isEmpty, "AppKit hands it no drag")
            #expect(area.view.draggingEntered(drag).isEmpty)
            #expect(!area.view.performDragOperation(drag))
            #expect(area.taken.isEmpty)
            #expect(area.view.hitTest(.zero) == nil)

            area.view.isEnabled = true
            #expect(area.view.registeredDraggedTypes.contains(.fileURL))
        }

        @Test func anAreaDisabledWhileADragHoversItSaysTheDragLeft() throws {
            let notes = try DroppedFilesTests.file(Data("notes".utf8), extension: "md")
            defer { DroppedFilesTests.remove(notes) }
            let pasteboard = Self.pasteboard(files: [notes])
            defer { pasteboard.releaseGlobally() }
            let area = Area()

            _ = area.view.draggingEntered(DraggingInfo(pasteboard))
            area.view.isEnabled = false

            #expect(area.hovers == [true, false])
        }
    }

    /// DraggingInfo is a drag from another app carrying a pasteboard, as AppKit hands it to the view
    /// it hovers.
    final class DraggingInfo: NSObject, NSDraggingInfo {
        let draggingPasteboard: NSPasteboard
        var draggingFormation = NSDraggingFormation.default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1

        @MainActor
        init(_ pasteboard: NSPasteboard) {
            draggingPasteboard = pasteboard
        }

        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { [.copy, .link, .generic, .move] }
        var draggingLocation: NSPoint { .zero }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }

        func slideDraggedImage(to screenPoint: NSPoint) {}

        func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}

        func resetSpringLoading() {}
    }
#endif
