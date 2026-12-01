import Foundation

/// MessageImage is an image the user gives the agent with a message, ready for the service: PNG,
/// JPEG, GIF or WebP within the limits the service holds a message to (`MessageImage.Limits`),
/// with a small preview the app shows meanwhile. `ImagePreparation` makes one from what the user
/// pasted or dropped.
public struct MessageImage: Sendable, Identifiable, Equatable {
    public let id: UUID
    /// The type of the image: image/png, image/jpeg, image/gif or image/webp.
    public let mediaType: String
    /// The image the agent is given.
    public let data: Data
    /// Its size, in pixels.
    public let width: Int
    public let height: Int
    /// A JPEG or PNG copy at most `Limits.previewSide` pixels on its long edge, which the composer
    /// and the conversation show until the service gives its own.
    public let preview: Data

    public init(id: UUID = UUID(), mediaType: String, data: Data, width: Int, height: Int, preview: Data) {
        self.id = id
        self.mediaType = mediaType
        self.data = data
        self.width = width
        self.height = height
        self.preview = preview
    }

    /// Two images are the same when they carry the same id: the bytes of an image never change
    /// once prepared, and comparing them would cost a read of megabytes.
    public static func == (lhs: MessageImage, rhs: MessageImage) -> Bool {
        lhs.id == rhs.id && lhs.mediaType == rhs.mediaType && lhs.data.count == rhs.data.count
    }

    /// The image as the service takes it.
    var attachment: Hubloo_V1_ImageAttachment {
        var attachment = Hubloo_V1_ImageAttachment()
        attachment.mediaType = mediaType
        attachment.data = data
        return attachment
    }

    /// Limits are those the service holds the images of a message to, which those of the model
    /// set: an image of a long conversation is taken at 2,000 pixels a side at most, and at 5 MB
    /// once in base64.
    public enum Limits {
        /// The most images of one message.
        public static let images = 20
        /// The most bytes of one image.
        public static let bytes = 3_932_160
        /// The most bytes of the images of one message.
        public static let totalBytes = 15 << 20
        /// The longest side of an image, in pixels.
        public static let side = 2_000
        /// The longest side of a preview, in pixels: a thumbnail of the conversation on a Retina
        /// screen.
        public static let previewSide = 384
    }

    /// The code of the error of the service that refuses an image of a message.
    public static let refusedCode = "INVALID_IMAGE"

    /// Whether images fit the limits of one message.
    public static func fit(_ images: [MessageImage]) -> Bool {
        images.count <= Limits.images && images.reduce(0) { $0 + $1.data.count } <= Limits.totalBytes
    }
}

/// ImagesSent keeps the images of the last messages sent with images, by the identifier of their
/// message, until their agent takes them: a message waiting in the queue of the agent comes back
/// to edit with its images as they were sent, where the service keeps only their previews. It holds
/// a few messages at most, the oldest let go first.
struct ImagesSent {
    /// The most messages whose images are kept.
    static let limit = 20

    private var images: [String: [MessageImage]] = [:]
    private var order: [String] = []

    /// Keeps the images of the message clientMessageID; none kept for a message without images.
    mutating func keep(_ images: [MessageImage], of clientMessageID: String) {
        guard !images.isEmpty else { return }
        self.images[clientMessageID] = images
        order.append(clientMessageID)
        let excess = order.count - Self.limit
        if excess > 0 {
            for gone in order.prefix(excess) { self.images[gone] = nil }
            order.removeFirst(excess)
        }
    }

    /// Takes the images of the message clientMessageID, which no longer keeps them.
    mutating func take(_ clientMessageID: String) -> [MessageImage] {
        guard let taken = images.removeValue(forKey: clientMessageID) else { return [] }
        order.removeAll { $0 == clientMessageID }
        return taken
    }

    /// The number of messages whose images are kept, for the tests.
    var count: Int { images.count }
}
