import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import DesignSystem

/// What a row decodes of the bytes an agent sends, at what size, and how many of them it keeps.
@Suite struct RowImageTests {
    /// An image of width by height pixels encoded as type.
    private static func encoded(_ type: UTType, width: Int, height: Int) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(
            destination, try MessageImageLayoutTests.image(width: width, height: height).image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// A page of PDF filled red.
    private static func pdf() throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 100)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    @Test func aRowDecodesOnlyTheTypesOfImageAMessageCarries() throws {
        let png = try Self.encoded(.png, width: 80, height: 40)
        let jpeg = try Self.encoded(.jpeg, width: 80, height: 40)
        let tiff = try Self.encoded(.tiff, width: 80, height: 40)
        let pdf = try Self.pdf()

        #expect(RowImage.decode(png, maxPixelSize: 256) != nil)
        #expect(RowImage.decode(jpeg, maxPixelSize: 256) != nil)
        // ImageIO reads a TIFF; a row does not, whatever the file says it is.
        let source = try #require(CGImageSourceCreateWithData(tiff as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil)
        #expect(RowImage.decode(tiff, maxPixelSize: 256) == nil)
        #expect(RowImage.decode(tiff, maxPixelSize: 256, mediaType: "image/png") == nil)
        #expect(RowImage.decode(tiff, maxPixelSize: 256, mediaType: "image/heic") == nil)
        #expect(RowImage.decode(pdf, maxPixelSize: 256) == nil)
        #expect(RowImage.decode(pdf, maxPixelSize: 256, mediaType: "image/png") == nil)
        #expect(RowImage.decode(Data("no image".utf8), maxPixelSize: 256) == nil)
        let images = RowImages(limit: 4)
        #expect(images.image(for: "renamed.png", data: tiff, maxPixelSize: 256, mediaType: "image/png") == nil)
        #expect(images.cost == 0, "nothing kept")
    }

    @Test func anImageIsDecodedOnlyAsTheTypeItWasDeclared() throws {
        let png = try Self.encoded(.png, width: 80, height: 40)

        #expect(RowImage.decode(png, maxPixelSize: 256, mediaType: "image/png") != nil)
        #expect(RowImage.decode(png, maxPixelSize: 256, mediaType: "IMAGE/PNG; charset=binary") != nil)
        #expect(RowImage.decode(png, maxPixelSize: 256, mediaType: "image/jpeg") == nil, "a PNG sent as a JPEG")
        #expect(RowImage.decode(png, maxPixelSize: 256, mediaType: "application/x-nothing") == nil)
        #expect(RowImage.decode(png, maxPixelSize: 256, mediaType: "") == nil)
    }

    @Test func anImageOfTooManyPixelsIsNotDecoded() throws {
        let png = try Self.encoded(.png, width: 800, height: 400)

        let pixels = 800 * 400
        #expect(RowImage.decode(png, maxPixelSize: 256, mediaType: nil, maximumPixels: pixels) != nil)
        #expect(RowImage.decode(png, maxPixelSize: 256, mediaType: nil, maximumPixels: pixels - 1) == nil)
        #expect(RowImage.maximumPixels == 100_000_000)
    }

    @Test func theSizeAskedIsKeptWithinTheBounds() throws {
        let long = try Self.encoded(.png, width: 5000, height: 10)

        let huge = try #require(RowImage.decode(long, maxPixelSize: 100_000))
        #expect(huge.image.width == RowImage.maximumPixelSize)
        let square = try Self.encoded(.png, width: 40, height: 40)
        let tiny = try #require(RowImage.decode(square, maxPixelSize: -5))
        #expect(tiny.image.width == 1 && tiny.image.height == 1)
        #expect(
            [1, 256, 257, 600, 2048, 2049, 100_000].map(RowImages.bucket)
                == [256, 256, 512, 1024, 2048, 4096, 4096])
    }

    @Test func theImagesKeptWeighABoundedNumberOfBytes() throws {
        let png = try Self.encoded(.png, width: 100, height: 100)
        let weight = try #require(RowImage.decode(png, maxPixelSize: 256)).cost
        let images = RowImages(limit: 10, costLimit: weight * 2 + weight / 2)

        #expect(images.cachedImage(for: "a", maxPixelSize: 256) == nil, "nothing decoded yet")
        let first = try #require(images.image(for: "a", data: png, maxPixelSize: 256))
        #expect(images.cachedImage(for: "a", maxPixelSize: 256) === first)
        _ = images.image(for: "b", data: png, maxPixelSize: 256)
        _ = images.cachedImage(for: "a", maxPixelSize: 256)
        _ = images.image(for: "c", data: png, maxPixelSize: 256)

        #expect(images.count == 2 && images.cost == weight * 2)
        #expect(images.cachedImage(for: "b", maxPixelSize: 256) == nil, "the one read least recently let go")
        #expect(images.cachedImage(for: "a", maxPixelSize: 256) === first)
        #expect(images.cachedImage(for: "c", maxPixelSize: 256) != nil)

        // An image heavier than the whole store is drawn, and not kept.
        let light = RowImages(limit: 10, costLimit: weight - 1)
        #expect(light.image(for: "a", data: png, maxPixelSize: 256) != nil)
        #expect(light.cost == 0 && light.cachedImage(for: "a", maxPixelSize: 256) == nil)
    }
}
