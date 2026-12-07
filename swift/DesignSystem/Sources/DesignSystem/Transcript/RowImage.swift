#if os(macOS)
    import CoreGraphics
    import Foundation
    import ImageIO
    import Synchronization
    import UniformTypeIdentifiers

    /// RowImage is an image a row of the conversation draws, decoded once: the thumbnail of an image
    /// a message carried. It is immutable, so any thread lays it out and draws it.
    public final class RowImage: @unchecked Sendable {
        public let image: CGImage

        public init(_ image: CGImage) {
            self.image = image
        }

        /// Its width over its height.
        public var aspect: CGFloat {
            CGFloat(image.width) / CGFloat(max(image.height, 1))
        }

        /// The types of image a row decodes, those a message or a card carries: PNG, JPEG, HEIC, GIF
        /// and WebP. ImageIO reads many more (PDF, TIFF, the raw formats of cameras, PSD, OpenEXR,
        /// JPEG 2000), each a parser of its own that bytes an agent sent need not reach.
        static let decodedTypes: Set<String> = Set([UTType.png, .jpeg, .heic, .gif, .webP].map(\.identifier))

        /// The most pixels an image may hold to be decoded, read from its header before anything
        /// decodes: a few megabytes of PNG can declare a canvas of thirty thousand pixels a side.
        static let maximumPixels = 100_000_000

        /// The longest edge an image is decoded at, whatever is asked: the widest card on a Retina
        /// screen, at the largest zoom.
        public static let maximumPixelSize = 4096

        /// The bytes the image holds decoded.
        var cost: Int { image.bytesPerRow * image.height }

        /// The image of data, at most maxPixelSize on its long edge, 1 to `maximumPixelSize`, and
        /// upright; nil when data is no image ImageIO reads, an image of a type a row does not
        /// decode (`decodedTypes`), more than `maximumPixels` pixels, or, when mediaType names the
        /// type data was declared as ("image/png"), an image of another type.
        public static func decode(_ data: Data, maxPixelSize: Int, mediaType: String? = nil) -> RowImage? {
            decode(data, maxPixelSize: maxPixelSize, mediaType: mediaType, maximumPixels: maximumPixels)
        }

        /// The image of data, decoded only when it holds maximumPixels pixels at most.
        static func decode(_ data: Data, maxPixelSize: Int, mediaType: String?, maximumPixels: Int) -> RowImage? {
            let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
                let type = CGImageSourceGetType(source) as String?, decodedTypes.contains(type),
                mediaType.map({ declaredType($0) == type }) ?? true,
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = properties[kCGImagePropertyPixelWidth] as? Int,
                let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0,
                width <= maximumPixels / height
            else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(max(maxPixelSize, 1), maximumPixelSize),
                kCGImageSourceShouldCacheImmediately: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(RowImage.init)
        }

        /// The type of image a media type names, nil for one that names none.
        private static func declaredType(_ mediaType: String) -> String? {
            let bare = mediaType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return UTType(mimeType: bare.lowercased())?.identifier
        }

        /// The rectangle the image fits a frame with, whole, centered: clear bands along its short side.
        func fitting(_ frame: CGRect) -> CGRect {
            guard frame.width > 0, frame.height > 0 else { return frame }
            let scale = min(frame.width / CGFloat(image.width), frame.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            return CGRect(
                x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width,
                height: size.height)
        }

        /// The rectangle the image fills a frame with, cropped on its long side, centered.
        func filling(_ frame: CGRect) -> CGRect {
            guard frame.width > 0, frame.height > 0 else { return frame }
            let scale = max(frame.width / CGFloat(image.width), frame.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            return CGRect(
                x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width,
                height: size.height)
        }
    }

    /// RowImages keeps the images of the rows decoded by a key the screen gives, such as the item of
    /// a message and the place of the image in it, and by the size they are decoded at, which follows
    /// the zoom: a row laid out again, at another width or once scrolled back, decodes nothing. The
    /// images of the cards are decoded at a few sizes only (`bucket(_:)`), so the widths a resize
    /// goes through share one. It holds a bounded number of them, and a bounded number of bytes, the
    /// one used least recently let go first. Any thread reads and fills it: a task decodes an image
    /// ahead of the layout that draws it, and a layout that finds none draws its placeholder.
    public final class RowImages: Sendable {
        /// The images of every conversation of the app.
        public static let shared = RowImages()
        /// The longest side the images are decoded at: the box of a thumbnail on a Retina screen, at
        /// the zoom of the code running.
        public static var maxPixelSize: Int { Int(max(Size.messageImageWidth, Size.messageImageHeight) * 2) }

        /// The sizes the image of a card is decoded at, on its long edge.
        static let buckets = [256, 512, 1024, 2048, RowImage.maximumPixelSize]

        /// The size an image asked at most pixels on its long edge is decoded at: the first of
        /// `buckets` that holds it, the largest past them.
        public static func bucket(_ pixels: Int) -> Int {
            buckets.first { $0 >= pixels } ?? RowImage.maximumPixelSize
        }

        /// An image held, with what it weighs and when it was last read.
        private struct Entry {
            let image: RowImage
            let cost: Int
            var lastUse: UInt64
        }

        private struct Held {
            var images: [String: Entry] = [:]
            var cost = 0
            var clock: UInt64 = 0
        }

        private let held = Mutex(Held())
        private let limit: Int
        private let costLimit: Int

        /// A store of at most limit images weighing costLimit bytes in all, 256 MB unless given: an
        /// image that weighs more alone is decoded each time it is asked.
        public init(limit: Int = 300, costLimit: Int = 256 << 20) {
            self.limit = limit
            self.costLimit = costLimit
        }

        /// The image of key, decoded from data the first time at the size of a thumbnail; nil when
        /// data is no image a row decodes.
        public func image(for key: String, data: Data) -> RowImage? {
            let pixels = Self.maxPixelSize
            return image(at: "\(key)@\(pixels)", data: data, pixels: pixels, mediaType: nil)
        }

        /// The image of key, decoded from data the first time at `bucket(maxPixelSize)` on its long
        /// edge, as an asset of a card is, at the size it is drawn; nil when data is no image a row
        /// decodes, or when mediaType, the type data was declared as, names another. Each bucket is
        /// kept apart. A task away from the main thread calls it ahead of the layout, which then
        /// finds the image with `cachedImage(for:maxPixelSize:)`.
        public func image(for key: String, data: Data, maxPixelSize: Int, mediaType: String? = nil) -> RowImage? {
            let pixels = Self.bucket(maxPixelSize)
            return image(at: "\(key)@\(pixels)", data: data, pixels: pixels, mediaType: mediaType)
        }

        /// The image of key at `bucket(maxPixelSize)` when it was decoded already, nil otherwise: it
        /// decodes nothing, so a layout on the main thread draws its placeholder rather than wait.
        public func cachedImage(for key: String, maxPixelSize: Int) -> RowImage? {
            lookUp("\(key)@\(Self.bucket(maxPixelSize))")
        }

        private func image(at key: String, data: Data, pixels: Int, mediaType: String?) -> RowImage? {
            if let image = lookUp(key) { return image }
            // Decoded outside the lock: two threads may decode the same image, never wait on each other.
            guard let image = RowImage.decode(data, maxPixelSize: pixels, mediaType: mediaType) else { return nil }
            keep(image, at: key)
            return image
        }

        /// The image held at key, now the one used last.
        private func lookUp(_ key: String) -> RowImage? {
            held.withLock { held in
                guard var entry = held.images[key] else { return nil }
                held.clock += 1
                entry.lastUse = held.clock
                held.images[key] = entry
                return entry.image
            }
        }

        /// Holds image at key, letting go of the images used least recently past the bounds.
        private func keep(_ image: RowImage, at key: String) {
            let cost = image.cost
            guard cost <= costLimit else { return }
            held.withLock { held in
                guard held.images[key] == nil else { return }
                held.clock += 1
                held.images[key] = Entry(image: image, cost: cost, lastUse: held.clock)
                held.cost += cost
                while held.images.count > limit || held.cost > costLimit,
                    let oldest = held.images.min(by: { $0.value.lastUse < $1.value.lastUse })
                {
                    held.images[oldest.key] = nil
                    held.cost -= oldest.value.cost
                }
            }
        }

        /// The number of images held, for the tests.
        var count: Int { held.withLock { $0.images.count } }

        /// The bytes the images held weigh, for the tests.
        var cost: Int { held.withLock { $0.cost } }
    }
#endif
