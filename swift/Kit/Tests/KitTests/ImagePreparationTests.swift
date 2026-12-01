import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Kit

@Suite struct ImagePreparationTests {
    /// An image of width by height pixels: one flat color, or noise, which no codec shrinks much;
    /// with alpha, its pixels half transparent.
    static func image(width: Int, height: Int, noise: Bool = false, alpha: Bool = false) throws -> CGImage {
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        var seed: UInt32 = 7
        for index in stride(from: 0, to: pixels.count, by: 4) {
            if noise {
                for channel in 0..<3 {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    pixels[index + channel] = UInt8(truncatingIfNeeded: seed >> 24)
                }
            } else {
                pixels[index] = 40
                pixels[index + 1] = 120
                pixels[index + 2] = 200
            }
            pixels[index + 3] = alpha ? 128 : 255
        }
        let info = alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: space, bitmapInfo: info.rawValue))
        return try #require(context.makeImage())
    }

    /// The image encoded in type, with the properties given, such as an orientation.
    static func encoded(_ image: CGImage, as type: UTType, properties: [CFString: Any] = [:]) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// The size of an encoded image, in pixels.
    static func size(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (width, height)
    }

    static var canWriteHEIC: Bool {
        (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains(UTType.heic.identifier)
    }

    @Test func sendsALightImageTheServiceTakesAsItIs() throws {
        let png = try #require(Self.encoded(try Self.image(width: 800, height: 600), as: .png))

        let prepared = try #require(ImagePreparation.prepare(png))

        #expect(prepared.mediaType == "image/png")
        #expect(prepared.data == png)
        #expect(prepared.width == 800 && prepared.height == 600)
        let preview = try #require(Self.size(of: prepared.preview))
        #expect(preview.width == 384 && preview.height == 288)
    }

    @Test func drawsALargeScreenshotWithinTheSidesAsPNG() throws {
        let png = try #require(Self.encoded(try Self.image(width: 3_000, height: 1_500), as: .png))

        let prepared = try #require(ImagePreparation.prepare(png))

        #expect(prepared.mediaType == "image/png")
        #expect(prepared.width == 2_000 && prepared.height == 1_000)
        #expect(Self.size(of: prepared.data).map { [$0.width, $0.height] } == [2_000, 1_000])
        #expect(Self.size(of: prepared.preview).map { [$0.width, $0.height] } == [384, 192])
    }

    @Test func drawsALargePhotoWithinTheSidesAsJPEG() throws {
        let jpeg = try #require(Self.encoded(try Self.image(width: 2_400, height: 1_800, noise: true), as: .jpeg))

        let prepared = try #require(ImagePreparation.prepare(jpeg))

        #expect(prepared.mediaType == "image/jpeg")
        #expect(prepared.width == 2_000 && prepared.height == 1_500)
        #expect(prepared.data.count <= MessageImage.Limits.bytes)
    }

    @Test func keepsTheTransparencyOfAnImageDrawnAgain() throws {
        let png = try #require(Self.encoded(try Self.image(width: 2_400, height: 200, alpha: true), as: .png))

        let prepared = try #require(ImagePreparation.prepare(png))

        #expect(prepared.mediaType == "image/png")
        #expect(prepared.width == 2_000)
        #expect(Self.size(of: prepared.preview)?.width == 384)
    }

    @Test(.enabled(if: canWriteHEIC, "needs a Mac that writes HEIC"))
    func convertsAPhotoOfThePhotosToJPEG() throws {
        let heic = try #require(Self.encoded(try Self.image(width: 640, height: 480, noise: true), as: .heic))

        let prepared = try #require(ImagePreparation.prepare(heic))

        #expect(prepared.mediaType == "image/jpeg")
        #expect(prepared.width == 640 && prepared.height == 480)
        let source = try #require(CGImageSourceCreateWithData(prepared.data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
    }

    @Test func convertsAnImageTheServiceDoesNotTake() throws {
        let tiff = try #require(Self.encoded(try Self.image(width: 300, height: 200), as: .tiff))

        let prepared = try #require(ImagePreparation.prepare(tiff))

        #expect(prepared.mediaType == "image/png")
        #expect(prepared.width == 300 && prepared.height == 200)
    }

    @Test func turnsAPhotoUpright() throws {
        // Orientation 6: the camera was turned, the pixels are drawn a quarter turn clockwise.
        let jpeg = try #require(
            Self.encoded(
                try Self.image(width: 400, height: 300), as: .jpeg, properties: [kCGImagePropertyOrientation: 6]))

        let prepared = try #require(ImagePreparation.prepare(jpeg))

        #expect(prepared.mediaType == "image/jpeg")
        #expect(prepared.width == 300 && prepared.height == 400)
    }

    @Test func shrinksAnImageTooHeavyUntilItFits() throws {
        let image = try Self.image(width: 1_500, height: 1_500, noise: true, alpha: true)

        let encoded = try #require(ImagePreparation.encode(image, alpha: true, lossless: true))

        #expect(encoded.mediaType == "image/png")
        #expect(encoded.data.count <= MessageImage.Limits.bytes)
        #expect(encoded.width < 1_500 && encoded.width == encoded.height)
    }

    @Test func refusesWhatIsNoImage() {
        #expect(ImagePreparation.prepare(Data("not an image".utf8)) == nil)
        #expect(ImagePreparation.prepare(Data()) == nil)
    }

    @Test func readsAnImageFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        try #require(Self.encoded(try Self.image(width: 10, height: 20), as: .png)).write(to: url)

        let prepared = try #require(ImagePreparation.prepare(contentsOf: url))

        #expect(prepared.width == 10 && prepared.height == 20)
        #expect(ImagePreparation.prepare(contentsOf: url.appendingPathExtension("missing")) == nil)
    }

    @Test func fitsTheLimitsOfAMessage() {
        let small = MessageImage(mediaType: "image/png", data: Data(count: 10), width: 1, height: 1, preview: Data())
        let heavy = MessageImage(
            mediaType: "image/png", data: Data(count: MessageImage.Limits.bytes), width: 1, height: 1, preview: Data())

        #expect(MessageImage.fit(Array(repeating: small, count: MessageImage.Limits.images)))
        #expect(!MessageImage.fit(Array(repeating: small, count: MessageImage.Limits.images + 1)))
        #expect(MessageImage.fit(Array(repeating: heavy, count: 4)))
        #expect(!MessageImage.fit(Array(repeating: heavy, count: 5)))
    }
}
