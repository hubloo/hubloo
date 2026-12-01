import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// ImagePreparation turns what the user pastes or drops into an image the service takes. The app
/// does it rather than the service: ImageIO reads every format of the Mac, HEIC from the photos
/// among them, which the service could not, and an image shrunk here is what crosses to the
/// machine, later over the network. The service still checks the limits.
///
/// An image the service takes as it is (a PNG, a JPEG or a GIF of one frame, upright, within the
/// sides, light) goes untouched. Any other is drawn again within `MessageImage.Limits.side`,
/// upright, its first frame for an animation: as PNG when it has transparency or came lossless,
/// such as a screenshot, while that stays light, as JPEG otherwise. A WebP is always drawn again:
/// the service cannot read every WebP, an animated one among them, to make its preview. Each gets a
/// preview the composer and the conversation show.
public enum ImagePreparation {
    /// The bytes under which an image the service takes is sent as it is.
    static let lightBytes = 1 << 20
    /// The bytes under which an image drawn again stays PNG when it came lossless.
    static let pngBytes = 2 << 20
    /// The quality of the JPEG of an image drawn again, and of a preview.
    static let jpegQuality = 0.85
    static let previewQuality = 0.8

    /// The media types the service takes as they are, by the type ImageIO reads.
    static let mediaTypes: [String: String] = [
        UTType.png.identifier: "image/png",
        UTType.jpeg.identifier: "image/jpeg",
        UTType.gif.identifier: "image/gif",
    ]

    /// The types read losslessly, whose image drawn again stays PNG while it is light.
    private static let lossless: Set<String> = [
        UTType.png.identifier, UTType.gif.identifier, UTType.tiff.identifier, UTType.bmp.identifier,
    ]

    /// The image of the file at url ready for the service; nil when it is no image ImageIO reads.
    public static func prepare(contentsOf url: URL) -> MessageImage? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return prepare(data)
    }

    /// The image of data ready for the service; nil when it is no image ImageIO reads.
    public static func prepare(_ data: Data) -> MessageImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
            CGImageSourceGetCount(source) > 0, let type = CGImageSourceGetType(source) as String?,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        // The file says whether it has transparency: ImageIO decodes many opaque images, the photos
        // of the phone among them, with an alpha channel they do not use.
        let alpha = properties[kCGImagePropertyHasAlpha] as? Bool ?? false
        let longest = max(width, height)
        if let mediaType = mediaTypes[type], CGImageSourceGetCount(source) == 1, longest <= MessageImage.Limits.side,
            data.count <= lightBytes, orientation == 1
        {
            guard let image = thumbnail(of: source, side: min(longest, MessageImage.Limits.previewSide)),
                let preview = Self.data(of: image, type: alpha ? .png : .jpeg, quality: previewQuality)
            else { return nil }
            return MessageImage(mediaType: mediaType, data: data, width: width, height: height, preview: preview)
        }
        guard let image = thumbnail(of: source, side: min(longest, MessageImage.Limits.side)) else { return nil }
        return encode(image, alpha: alpha, lossless: lossless.contains(type))
    }

    /// The image of source drawn upright within side pixels on its long edge.
    private static func thumbnail(of source: CGImageSource, side: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// An image encoded for the service, with its preview: PNG when it has transparency, or came
    /// lossless and stays light; JPEG otherwise. An image too heavy still is drawn smaller until it
    /// fits.
    static func encode(_ image: CGImage, alpha: Bool, lossless: Bool) -> MessageImage? {
        var image = image
        for _ in 0..<4 {
            if let (mediaType, data) = encoded(image, alpha: alpha, lossless: lossless) {
                guard let preview = preview(of: image, alpha: alpha) else { return nil }
                return MessageImage(
                    mediaType: mediaType, data: data, width: image.width, height: image.height, preview: preview)
            }
            guard let smaller = scaled(image, by: 0.75, alpha: alpha) else { return nil }
            image = smaller
        }
        return nil
    }

    /// The bytes of an image for the service and their type, nil when it is too heavy as it is.
    private static func encoded(_ image: CGImage, alpha: Bool, lossless: Bool) -> (String, Data)? {
        if alpha {
            guard let data = data(of: image, type: .png), data.count <= MessageImage.Limits.bytes else { return nil }
            return ("image/png", data)
        }
        if lossless, let data = data(of: image, type: .png), data.count <= pngBytes {
            return ("image/png", data)
        }
        guard let data = data(of: image, type: .jpeg, quality: jpegQuality), data.count <= MessageImage.Limits.bytes
        else { return nil }
        return ("image/jpeg", data)
    }

    /// The preview of an image drawn again: PNG when it has transparency, JPEG otherwise.
    private static func preview(of image: CGImage, alpha: Bool) -> Data? {
        let longest = max(image.width, image.height)
        let small =
            longest > MessageImage.Limits.previewSide
            ? scaled(image, by: Double(MessageImage.Limits.previewSide) / Double(longest), alpha: alpha) : image
        guard let small else { return nil }
        return data(of: small, type: alpha ? .png : .jpeg, quality: previewQuality)
    }

    /// The image encoded in type.
    static func data(of image: CGImage, type: UTType, quality: Double? = nil) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            return nil
        }
        var properties: [CFString: Any] = [:]
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// The image drawn at factor of its size, at least a pixel a side, with an alpha channel or not.
    static func scaled(_ image: CGImage, by factor: Double, alpha: Bool) -> CGImage? {
        let width = max(Int((Double(image.width) * factor).rounded()), 1)
        let height = max(Int((Double(image.height) * factor).rounded()), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: image.colorSpace ?? space,
                bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)
                ?? CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
