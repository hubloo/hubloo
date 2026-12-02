import AppKit
import CoreGraphics
import FeatureCore
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Composer
@testable import Kit

/// How the composer takes the images of a paste, a drop or the paperclip, and sends them with the
/// message.
@MainActor
@Suite struct ComposerImageTests {
    private func model(_ session: Hubloo_V1_Session = Sessions.session()) -> (ComposerModel, RecordingCommands) {
        let commands = RecordingCommands()
        let model = ComposerModel(
            sessionID: Sessions.id, store: Sessions.store(session), commands: commands)
        return (model, commands)
    }

    /// A black image of width by height pixels encoded in type; no bytes when it cannot be drawn,
    /// which no test takes for an image.
    static func image(width: Int = 40, height: Int = 30, as type: UTType = .png) -> Data {
        let data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let image = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// A pasteboard of its own, which the test empties when it ends.
    static func pasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.hubloo.tests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    /// A file holding data, under a name with extension, removed when the test ends.
    static func file(_ data: Data, extension: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + `extension`)
        try data.write(to: url)
        return url
    }

    // MARK: - Pasteboards

    @Test func aScreenshotOnThePasteboardIsAnImage() {
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        let png = Self.image()
        pasteboard.setData(png, forType: .png)

        #expect(PasteboardImages.holds(pasteboard))
        #expect(PasteboardImages.read(pasteboard) == [.data(png)])
    }

    @Test func eachItemOfThePasteboardGivesItsImage() {
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        let first = NSPasteboardItem()
        first.setData(Self.image(width: 10), forType: .png)
        let second = NSPasteboardItem()
        second.setData(Self.image(width: 20, as: .tiff), forType: .tiff)
        pasteboard.writeObjects([first, second])

        #expect(
            PasteboardImages.read(pasteboard) == [
                .data(Self.image(width: 10)), .data(Self.image(width: 20, as: .tiff)),
            ])
    }

    @Test func aSourceThatPrefersTextLeavesThePasteToTheText() {
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("A1\tB1", forType: .string)
        item.setData(Self.image(), forType: .png)
        pasteboard.writeObjects([item])

        #expect(PasteboardImages.read(pasteboard) == nil)
    }

    @Test func aDropThatHoldsAnImageIsTheImage() {
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        let png = Self.image()
        item.setString("https://example.com/cat.png", forType: .string)
        item.setData(png, forType: .png)
        pasteboard.writeObjects([item])

        #expect(PasteboardImages.holds(pasteboard))
        #expect(PasteboardImages.read(pasteboard, dropped: true) == [.data(png)])
    }

    @Test func aSourceThatPrefersTheImageGivesTheImage() {
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        let tiff = Self.image(as: .tiff)
        item.setData(tiff, forType: .tiff)
        item.setString("https://example.com/cat.png", forType: .string)
        pasteboard.writeObjects([item])

        #expect(PasteboardImages.read(pasteboard) == [.data(tiff)])
    }

    @Test func aTextAloneIsNoImage() {
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("hello", forType: .string)

        #expect(!PasteboardImages.holds(pasteboard))
        #expect(PasteboardImages.read(pasteboard) == nil)
    }

    @Test func imageFilesAreTakenAndTheirIconLeft() throws {
        let image = try Self.file(Self.image(), extension: "png")
        let text = try Self.file(Data("notes".utf8), extension: "txt")
        defer {
            try? FileManager.default.removeItem(at: image)
            try? FileManager.default.removeItem(at: text)
        }
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        // The Finder writes the files, and the picture of their icon beside them.
        pasteboard.writeObjects([image as NSURL, text as NSURL])
        pasteboard.addTypes([.tiff], owner: nil)
        pasteboard.setData(Self.image(as: .tiff), forType: .tiff)

        #expect(PasteboardImages.holds(pasteboard))
        #expect(PasteboardImages.read(pasteboard) == [.file(image)])
    }

    @Test func filesWithoutAnImageAreLeftToTheText() throws {
        let text = try Self.file(Data("notes".utf8), extension: "txt")
        defer { try? FileManager.default.removeItem(at: text) }
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects([text as NSURL])

        #expect(!PasteboardImages.holds(pasteboard))
        #expect(PasteboardImages.read(pasteboard) == nil)
    }

    @Test func thePaperclipAttachesTheImagesAndMentionsTheOtherFiles() {
        let urls = [
            URL(fileURLWithPath: "/tmp/a.png"), URL(fileURLWithPath: "/tmp/b.swift"),
            URL(fileURLWithPath: "/tmp/c.HEIC"),
        ]

        let split = Attachments.split(urls)

        #expect(split.images.map(\.lastPathComponent) == ["a.png", "c.HEIC"])
        #expect(split.others.map(\.lastPathComponent) == ["b.swift"])
    }

    // MARK: - The model

    @Test func anAttachedImageShowsAsAChipAndCanBeSentAlone() async {
        let (model, commands) = model()
        model.attach([.data(Self.image())])
        #expect(model.canSend, "a paste being prepared can be sent")

        await model.imagesPrepared()
        #expect(model.images.count == 1)
        #expect(model.images.first?.image.mediaType == "image/png")
        #expect(model.images.first?.isPreview == false)
        #expect(model.preparingImages == 0)

        await model.submit()
        #expect(commands.commands == [.send("", now: false)])
        #expect(commands.sentImages.map { $0.map(\.mediaType) } == [["image/png"]])
        #expect(model.images.isEmpty)
    }

    @Test func aSendWaitsForTheImagesBeingPrepared() async throws {
        let (model, commands) = model()
        let file = try Self.file(Self.image(), extension: "png")
        defer { try? FileManager.default.removeItem(at: file) }
        model.text = "what is wrong here?"
        model.attach([.file(file), .data(Self.image(width: 8, as: .jpeg))])

        await model.submit()

        #expect(commands.commands == [.send("what is wrong here?", now: false)])
        #expect(commands.sentImages.map { $0.map(\.mediaType) } == [["image/png", "image/jpeg"]])
    }

    @Test func whatIsNoImageIsLeftOut() async {
        let (model, _) = model()
        model.attach([.data(Data("not an image".utf8))])

        await model.imagesPrepared()

        #expect(model.images.isEmpty)
        #expect(model.preparingImages == 0)
        #expect(!model.canSend)
    }

    @Test func aMessageHoldsTwentyImagesAtMost() async {
        let (model, _) = model()
        model.attach(Array(repeating: .data(Self.image(width: 4, height: 4)), count: MessageImage.Limits.images + 3))

        await model.imagesPrepared()

        #expect(model.images.count == MessageImage.Limits.images)
    }

    @Test func aChipTakesItsImageOut() async {
        let (model, _) = model()
        model.attach([.data(Self.image(width: 10)), .data(Self.image(width: 20))])
        await model.imagesPrepared()

        model.removeImage(model.images[0].id)

        #expect(model.images.map(\.image.width) == [20])
    }

    /// A message of images alone given back goes again under its identifier; other images make
    /// another message, under a new one, which the service never mistakes for the first.
    @Test func aMessageGivenBackGoesAgainUnderItsIdentifierWithTheSameImagesAlone() async throws {
        let (model, commands) = model()
        commands.failsSending = true
        model.attach([.data(Self.image(width: 10))])
        await model.imagesPrepared()
        await model.submit()
        let first = try #require(commands.clientMessageIDs.first ?? nil)

        commands.failsSending = false
        await model.retrySend()
        #expect(commands.clientMessageIDs.last == first, "the same images go under the same identifier")

        commands.failsSending = true
        model.attach([.data(Self.image(width: 20))])
        await model.imagesPrepared()
        await model.submit()
        let second = try #require(commands.clientMessageIDs.last ?? nil)
        #expect(second != first, "other images are another message")

        commands.failsSending = false
        model.removeImage(model.images[0].id)
        model.attach([.data(Self.image(width: 30))])
        await model.imagesPrepared()
        await model.submit()
        #expect(commands.clientMessageIDs.last != second, "images swapped are another message")
    }

    @Test func imagesThatDidNotGoThroughComeBack() async {
        let (model, commands) = model()
        commands.failsSending = true
        model.attach([.data(Self.image())])
        await model.imagesPrepared()

        await model.submit()

        #expect(model.images.count == 1)
        #expect(model.sendFailed)
    }

    @Test func aRefusedImageIsSaidAndTakingAnImageOutClearsIt() async {
        let (model, commands) = model()
        commands.refusesImages = true
        model.text = "look"
        model.attach([.data(Self.image(width: 10)), .data(Self.image(width: 20))])
        await model.imagesPrepared()

        await model.submit()

        #expect(model.sendFailure == .imageRefused)
        #expect(model.images.count == 2)
        #expect(model.text == "look")
        model.removeImage(model.images[0].id)
        #expect(model.sendFailure == nil)
    }

    @Test func aFailureSaysWhetherAnImageWasRefused() {
        #expect(SendFailure(APIError(status: 400, code: "INVALID_IMAGE", message: "")) == .imageRefused)
        #expect(SendFailure(APIError(status: 400, code: "INVALID_ARGUMENT", message: "")) == .notSent)
        #expect(SendFailure(CancellationError()) == .notSent)
        #expect(SendFailure.imageRefused.text != SendFailure.notSent.text)
    }

    @Test func whileTheAgentWorksTheImagesGoAtOnceWithTheirMessage() async {
        let (model, commands) = model(Sessions.session(state: .working))
        model.text = "and this one"
        model.attach([.data(Self.image())])

        await model.submit()

        #expect(commands.commands == [.send("and this one", now: false)])
        #expect(commands.sentImages.map(\.count) == [1])
    }

    @Test func theImagesWaitWhileAPlanIsRevised() async throws {
        let (model, commands) = model(
            Sessions.session(state: .waiting, permission: (tool: "ExitPlanMode", input: #"{"plan":"Do it"}"#)))
        await model.answer(try #require(model.prompt), with: .revise)
        model.attach([.data(Self.image())])
        await model.imagesPrepared()

        model.text = "split the second step"
        await model.submit()

        #expect(commands.commands == [.planBack(requestID: "req_1", feedback: "split the second step")])
        #expect(model.images.count == 1)
    }
}
