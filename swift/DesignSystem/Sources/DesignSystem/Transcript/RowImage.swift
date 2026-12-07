#if os(macOS)
    import CoreGraphics
    import Foundation
    import ImageIO
    import Synchronization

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

        /// The image of data, at most maxPixelSize on its long edge and upright; nil when data is no
        /// image ImageIO reads.
        public static func decode(_ data: Data, maxPixelSize: Int) -> RowImage? {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(RowImage.init)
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
    /// the zoom: a row laid out again, at another width or once scrolled back, decodes nothing. It
    /// holds a bounded number of them, the oldest let go first.
    public final class RowImages: Sendable {
        /// The images of every conversation of the app.
        public static let shared = RowImages()
        /// The longest side the images are decoded at: the box of a thumbnail on a Retina screen, at
        /// the zoom of the code running.
        public static var maxPixelSize: Int { Int(max(Size.messageImageWidth, Size.messageImageHeight) * 2) }

        private struct Held {
            var images: [String: RowImage] = [:]
            var order: [String] = []
        }

        private let held = Mutex(Held())
        private let limit: Int

        /// A store of at most limit images.
        public init(limit: Int = 300) {
            self.limit = limit
        }

        /// The image of key, decoded from data the first time at the size of a thumbnail; nil when
        /// data is no image.
        public func image(for key: String, data: Data) -> RowImage? {
            image(for: key, data: data, maxPixelSize: Self.maxPixelSize)
        }

        /// The image of key, decoded from data the first time at most maxPixelSize on its long edge,
        /// as an asset of a card is, at the size it is drawn; nil when data is no image. Each size is
        /// kept apart.
        public func image(for key: String, data: Data, maxPixelSize pixels: Int) -> RowImage? {
            let key = "\(key)@\(pixels)"
            if let image = held.withLock({ $0.images[key] }) { return image }
            // Decoded outside the lock: two threads may decode the same image, never wait on each other.
            guard let image = RowImage.decode(data, maxPixelSize: pixels) else { return nil }
            held.withLock { held in
                guard held.images[key] == nil else { return }
                held.images[key] = image
                held.order.append(key)
                let excess = held.order.count - limit
                if excess > 0 {
                    for gone in held.order.prefix(excess) { held.images[gone] = nil }
                    held.order.removeFirst(excess)
                }
            }
            return image
        }

        /// The number of images held, for the tests.
        var count: Int { held.withLock { $0.images.count } }
    }
#endif
