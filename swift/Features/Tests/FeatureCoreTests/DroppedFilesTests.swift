import AppKit
import FeatureTesting
import Foundation
import Testing
import UniformTypeIdentifiers

@testable import FeatureCore

/// What a drop, or the paperclip, brings a composer: the images it attaches, and the other files it
/// mentions in the text.
@MainActor
@Suite struct DroppedFilesTests {
    /// A pasteboard of its own, which the test releases when it ends.
    private static func pasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.hubloo.tests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    /// A file holding data under a name with extension, which the test removes when it ends.
    static func file(_ data: Data, extension: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + `extension`)
        try data.write(to: url)
        return url
    }

    /// Removes the files of a test.
    static func remove(_ urls: URL...) {
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }

    private static let jpeg = SyntheticImages.jpeg(width: 32, height: 24)

    @Test func theImagesAmongTheFilesAreAttachedAndTheOthersMentioned() {
        let png = URL(fileURLWithPath: "/Users/me/shot.png")
        let notes = URL(fileURLWithPath: "/Users/me/notes.md")
        let photo = URL(fileURLWithPath: "/Users/me/photo.jpg")
        let folder = URL(fileURLWithPath: "/Users/me/dev/api", isDirectory: true)

        let files = DroppedFiles([png, notes, photo, folder])

        #expect(files.images == [.file(png), .file(photo)])
        #expect(files.others == [notes, folder])
    }

    @Test func filesDraggedFromTheFinderAreHeldAndRead() throws {
        let image = try Self.file(Self.jpeg, extension: "jpg")
        let notes = try Self.file(Data("notes".utf8), extension: "md")
        defer { Self.remove(image, notes) }
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects([notes as NSURL, image as NSURL])

        #expect(DroppedFiles.holds(pasteboard))
        #expect(DroppedFiles.read(pasteboard) == DroppedFiles(images: [.file(image)], others: [notes]))
    }

    @Test func aFileThatIsNoImageIsHeldToo() throws {
        let notes = try Self.file(Data("notes".utf8), extension: "md")
        defer { Self.remove(notes) }
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects([notes as NSURL])

        #expect(!PasteboardImages.holds(pasteboard), "no image among them")
        #expect(DroppedFiles.holds(pasteboard))
        #expect(DroppedFiles.read(pasteboard) == DroppedFiles(others: [notes]))
    }

    @Test func anImageDraggedFromABrowserIsTheImageItself() {
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setData(Self.jpeg, forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier))

        #expect(DroppedFiles.holds(pasteboard))
        #expect(DroppedFiles.read(pasteboard) == DroppedFiles(images: [.data(Self.jpeg)]))
    }

    @Test func aTextIsLeftToTheText() {
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("un texte", forType: .string)

        #expect(!DroppedFiles.holds(pasteboard))
        #expect(DroppedFiles.read(pasteboard) == nil)
    }

    @Test func aDropOfProvidersBringsItsFilesInTheirOrder() async throws {
        let image = try Self.file(Self.jpeg, extension: "jpg")
        let notes = try Self.file(Data("notes".utf8), extension: "md")
        defer { Self.remove(image, notes) }
        let providers = [
            NSItemProvider(object: notes as NSURL),
            NSItemProvider(item: Self.jpeg as NSData, typeIdentifier: UTType.jpeg.identifier),
            NSItemProvider(object: image as NSURL),
        ]

        let taken = await withCheckedContinuation { continuation in
            let accepted = DroppedFiles.load(providers) { continuation.resume(returning: $0) }
            #expect(accepted)
        }

        #expect(taken.images == [.data(Self.jpeg), .file(image)])
        #expect(taken.others == [notes])
    }

    @Test func aDropOfTextAloneIsRefused() {
        var taken = false
        #expect(!DroppedFiles.load([NSItemProvider(object: "un texte" as NSString)]) { _ in taken = true })
        #expect(!taken)
    }

    @Test func theWindowHandsEachDropToTheNewSessionOnce() {
        let navigation = Navigation()
        let files = DroppedFiles(others: [URL(fileURLWithPath: "/Users/me/notes.md")])

        navigation.dropOnNewSession(files)
        let first = navigation.newSessionDrop
        navigation.dropOnNewSession(files)

        #expect(first?.files == files)
        #expect(navigation.newSessionDrop != first, "the same files dropped again are another drop")
        #expect(navigation.takeNewSessionDrop() == files)
        #expect(navigation.newSessionDrop == nil, "the window keeps nothing of a drop taken")
        #expect(navigation.takeNewSessionDrop() == nil)
    }
}
