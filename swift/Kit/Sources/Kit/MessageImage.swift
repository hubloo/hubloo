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
