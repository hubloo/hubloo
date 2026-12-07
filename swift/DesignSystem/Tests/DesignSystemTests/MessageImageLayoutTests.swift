import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import DesignSystem

/// How a message of the user lays out the thumbnails of its images, offscreen.
@Suite struct MessageImageLayoutTests {
    private let width: CGFloat = 600

    /// An image of width by height pixels.
    static func image(width: Int, height: Int) throws -> RowImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return RowImage(try #require(context.makeImage()))
    }

    /// The image encoded as PNG.
    static func png(width: Int, height: Int) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try image(width: width, height: height).image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private func frames(_ layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .image(_, let frame, _, _) = item { frame } else { nil }
        }
    }

    private func bubble(_ layout: RowLayout) -> CGRect? {
        layout.items.compactMap { item in
            if case .bubble(let rect, _) = item { rect } else { nil }
        }.first
    }

    @Test func theThumbnailsStandOnTheRightAboveTheBubble() throws {
        let images = [try Self.image(width: 1_600, height: 1_000), try Self.image(width: 300, height: 400)]

        let layout = ConversationLayouts.userMessage(
            text: "What is wrong?", images: images, pastedLineCount: nil, actions: [.copy], showsActions: false,
            width: width)

        let frames = frames(layout)
        #expect(frames.count == 2)
        #expect(frames.map(\.size) == [CGSize(width: 160, height: 100), CGSize(width: 90, height: 120)])
        #expect(abs((frames.last?.maxX ?? 0) - width) < 0.5, "the last image ends on the right")
        #expect(frames[0].maxX + Spacing.xs == frames[1].minX)
        #expect(frames[0].maxY == frames[1].maxY, "the images of a line stand on its bottom")
        let rect = try #require(bubble(layout))
        #expect(rect.minY == (frames.map(\.maxY).max() ?? 0) + Spacing.xs)
        #expect(layout.height == rect.maxY)
        #expect(layout.imageCount == 2)
    }

    @Test func aMessageOfImagesAloneHasNoBubble() throws {
        let layout = ConversationLayouts.userMessage(
            text: "", images: [try Self.image(width: 100, height: 100)], pastedLineCount: nil, actions: [.copy],
            showsActions: false, width: width)

        #expect(bubble(layout) == nil)
        #expect(frames(layout) == [CGRect(x: width - 120, y: 0, width: 120, height: 120)])
        #expect(layout.height == 120)
    }

    @Test func theThumbnailsWrapPastTheRoomOfTheBubble() throws {
        let images = try (0..<5).map { _ in try Self.image(width: 1_600, height: 1_200) }

        let layout = ConversationLayouts.userMessage(
            text: "", images: images, pastedLineCount: nil, actions: [], showsActions: false, width: width)

        let frames = frames(layout)
        let lines = Set(frames.map(\.minY)).sorted()
        // Two thumbnails a line in the room of a bubble of a conversation 600 points wide.
        #expect(lines.count == 3)
        #expect(frames.allSatisfy { $0.minX >= width - Size.bubble(in: width) })
        #expect(frames.filter { $0.minY == lines[1] }.last.map { abs($0.maxX - width) < 0.5 } == true)
        #expect(lines[1] == lines[0] + 120 + Spacing.xs)
    }

    @Test func aThumbnailFitsItsBoxAndKeepsAShortestSide() {
        #expect(ConversationLayouts.messageImageSize(aspect: 4.0 / 3.0) == CGSize(width: 160, height: 120))
        #expect(ConversationLayouts.messageImageSize(aspect: 2) == CGSize(width: 160, height: 80))
        #expect(ConversationLayouts.messageImageSize(aspect: 0.5) == CGSize(width: 60, height: 120))
        #expect(ConversationLayouts.messageImageSize(aspect: 10) == CGSize(width: 160, height: 48))
        #expect(ConversationLayouts.messageImageSize(aspect: 0.1) == CGSize(width: 48, height: 120))
        #expect(ConversationLayouts.messageImageSize(aspect: .nan) == CGSize(width: 120, height: 120))
    }

    @Test func anImageIsCroppedToFillItsFrame() throws {
        let image = try Self.image(width: 200, height: 100)

        let filled = image.filling(CGRect(x: 0, y: 0, width: 100, height: 100))

        #expect(filled == CGRect(x: -50, y: 0, width: 200, height: 100))
    }

    @Test func aFittedImageIsNotCropped() throws {
        let image = try Self.image(width: 200, height: 100)
        let square = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(image.fitting(square) == CGRect(x: 0, y: 25, width: 100, height: 50))

        let fitted = try #require(
            Pixels(try band(of: [.image(image, frame: square, radius: 0, fit: .fit)], in: square)))
        let filled = try #require(
            Pixels(try band(of: [.image(image, frame: square, radius: 0, fit: .fill)], in: square)))

        #expect(fitted.alpha(x: 50, y: 10) == 0, "a clear band above")
        #expect(fitted.alpha(x: 50, y: 90) == 0, "a clear band below")
        #expect(fitted.alpha(x: 50, y: 50) == 255)
        #expect(fitted.alpha(x: 1, y: 50) == 255 && fitted.alpha(x: 98, y: 50) == 255, "its whole width shows")
        #expect(filled.alpha(x: 50, y: 10) == 255, "a filled image covers its frame")
    }

    @Test func theImagesOfTheRowsAreDecodedAtTheBucketOfTheSizeAsked() throws {
        let images = RowImages(limit: 4)
        let png = try Self.png(width: 800, height: 400)

        let small = try #require(images.image(for: "ast_1", data: png, maxPixelSize: 100))
        let large = try #require(images.image(for: "ast_1", data: png, maxPixelSize: 400))

        #expect(small.image.width == 256 && large.image.width == 512)
        #expect(images.image(for: "ast_1", data: Data(), maxPixelSize: 100) === small, "kept by its size")
        // The widths a resize goes through share one decode.
        #expect(images.image(for: "ast_1", data: Data(), maxPixelSize: 200) === small)
        #expect(images.cachedImage(for: "ast_1", maxPixelSize: 300) === large)
        #expect(images.count == 2)
    }

    /// The band of a row of items drawn in frame, at scale 1, over nothing.
    private func band(of items: [DrawItem], in frame: CGRect) throws -> CGImage {
        let paint = RowPaint(
            layout: RowLayout(width: frame.width, height: frame.height, items: items), origin: .zero, hovered: nil,
            isHovered: false, selectedRanges: [:], appearance: try #require(NSAppearance(named: .aqua)), scale: 1,
            colorSpace: try #require(CGColorSpace(name: CGColorSpace.sRGB)))
        return try #require(RowPainter.image(of: paint, in: frame))
    }

    @Test func theImagesOfTheRowsAreDecodedOnce() throws {
        let images = RowImages(limit: 2)
        let png = try Self.png(width: 800, height: 400)

        let first = try #require(images.image(for: "itm_1/0", data: png))
        #expect(images.image(for: "itm_1/0", data: Data()) === first, "a key decoded is never decoded again")
        #expect(first.image.width == RowImages.maxPixelSize)
        #expect(images.image(for: "itm_2/0", data: Data("no image".utf8)) == nil)

        _ = images.image(for: "itm_2/0", data: png)
        _ = images.image(for: "itm_3/0", data: png)
        #expect(images.count == 2)
        #expect(images.image(for: "itm_1/0", data: Data()) == nil, "the oldest image was let go")
    }

    @Test func aRowWithImagesMovesThemWithIt() throws {
        let layout = ConversationLayouts.userMessage(
            text: "", images: [try Self.image(width: 40, height: 40)], pastedLineCount: nil, actions: [],
            showsActions: false, width: 200)
        let moved = layout.offset(right: 10, down: 20)

        #expect(frames(moved).first?.origin == CGPoint(x: 90, y: 20))
        #expect(layout.items[0].isSame(as: layout.items[0]))
        #expect(!layout.items[0].isSame(as: moved.items[0]))
    }

    @Test func aRowDrawsItsImagesIntoItsBand() throws {
        let layout = ConversationLayouts.userMessage(
            text: "", images: [try Self.image(width: 40, height: 40)], pastedLineCount: nil, actions: [],
            showsActions: false, width: 200)
        let paint = RowPaint(
            layout: layout, origin: .zero, hovered: nil, isHovered: false, selectedRanges: [:],
            appearance: try #require(NSAppearance(named: .aqua)), scale: 1,
            colorSpace: try #require(CGColorSpace(name: CGColorSpace.sRGB)))

        let band = try #require(RowPainter.image(of: paint, in: CGRect(x: 0, y: 0, width: 200, height: layout.height)))

        #expect(band.width == 200 && band.height == Int(layout.height))
    }
}
