import CoreGraphics
import DesignSystem
import Foundation
import ImageIO
import Kit
import Testing
import UniformTypeIdentifiers

@testable import Chat

/// How the conversation shows the images a message of the user carried, laid out offscreen.
@Suite struct TranscriptImageTests {
    /// A preview of width by height pixels, as the service keeps it; no bytes when it cannot be
    /// drawn, which no test takes for an image.
    static func preview(width: Int, height: Int) -> Data {
        let data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let image = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private func layout(_ row: TranscriptRow) -> RowLayout {
        NativeRows.layout(row, state: RowState(), in: .background(width: 500, readingSize: .medium, zoom: .actualSize))
    }

    @Test func aMessageRowCarriesThePreviewsOfItsImages() throws {
        var builder = ItemBuilder()
        let previews = [Self.preview(width: 384, height: 216), Self.preview(width: 200, height: 300)]
        builder.user("What is wrong?", previews: previews)

        let rows = TranscriptBuilder().rows(for: builder.items)

        guard case .user(let user) = try #require(rows.first) else {
            Issue.record("the first row is not a message of the user")
            return
        }
        #expect(user.images.map(\.key) == ["itm_1/0", "itm_1/1"])
        #expect(user.images.map(\.data) == previews)
    }

    @Test func theRowLaysOutAThumbnailPerImageAboveItsBubble() {
        var builder = ItemBuilder()
        builder.user("Look", previews: [Self.preview(width: 384, height: 216), Self.preview(width: 200, height: 300)])
        let rows = TranscriptBuilder().rows(for: builder.items)

        let layout = layout(rows[0])

        #expect(layout.imageCount == 2)
        #expect(layout.texts.map(\.block.text.string) == ["Look"])
        let bottom = layout.items.compactMap { item -> CGFloat? in
            if case .image(_, let frame, _, _) = item { frame.maxY } else { nil }
        }.max()
        #expect((bottom ?? .infinity) < (layout.texts.first?.origin.y ?? 0))
    }

    @Test func aMessageWithoutImagesLaysOutAsBefore() {
        var builder = ItemBuilder()
        builder.user("Just text")
        let rows = TranscriptBuilder().rows(for: builder.items)

        let layout = layout(rows[0])

        #expect(layout.imageCount == 0)
        #expect(layout.texts.map(\.block.text.string) == ["Just text"])
    }

    @Test func aPreviewThatIsNoImageIsLeftOut() {
        var builder = ItemBuilder()
        builder.user("Broken", previews: [Data("not an image".utf8)])
        // The images decoded are kept by name for every test: a name of its own keeps another
        // test, running beside, from having decoded an image under it.
        var items = builder.items
        items[0].id = "itm_broken"
        let rows = TranscriptBuilder().rows(for: items)

        #expect(layout(rows[0]).imageCount == 0)
    }

    @Test func aPendingMessageShowsThePreviewsTheAppMade() {
        let image = MessageImage(
            mediaType: "image/png", data: Data([1]), width: 800, height: 600,
            preview: Self.preview(width: 384, height: 288))
        let row = UserRow(
            pending: PendingMessage(clientMessageID: "msg_9", sessionID: "ses_1", text: "", images: [image]))

        #expect(row.images.map(\.key) == ["msg_9/0"])
        let layout = layout(.user(row))
        #expect(layout.imageCount == 1)
        #expect(layout.texts.isEmpty)
    }

    @Test func twoPreviewsOfTheSameNameAreTheSame() {
        #expect(TranscriptImage(key: "itm_1/0", data: Data([1])) == TranscriptImage(key: "itm_1/0", data: Data([2])))
        #expect(TranscriptImage(key: "itm_1/0", data: Data([1])) != TranscriptImage(key: "itm_1/1", data: Data([1])))
    }
}
