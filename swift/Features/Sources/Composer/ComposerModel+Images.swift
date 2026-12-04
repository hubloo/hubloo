import DesignSystem
import FeatureCore
import Foundation
import Kit

/// The images attached to the message, which attachments holds.
extension ComposerModel {
    /// The images attached, in the order they came.
    public var images: [AttachedImage] { attachments.images }

    /// The number of pastes or drops of images still being prepared.
    public var preparingImages: Int { attachments.preparing }

    /// Prepares images and attaches those ImageIO reads, as far as a message holds them.
    public func attach(_ pasted: [PastedImage]) {
        attachments.attach(pasted)
    }

    /// take attaches the images a drop or the paperclip brings, and mentions the other files in the
    /// text, as the agent reads them.
    public func take(_ files: DroppedFiles) {
        attach(files.images)
        text = Attachments.appending(files.others.map(\.path), to: text)
    }

    /// Takes an image out of the message; the image the service refused may be that one.
    public func removeImage(_ id: AttachedImage.ID) {
        attachments.remove(id)
        if sendFailure == .imageRefused || (sendFailed && !canSend) { sendFailure = nil }
    }

    /// Returns once the images pasted so far are prepared and attached.
    func imagesPrepared() async {
        await attachments.prepared()
    }
}

extension AttachedImage {
    /// An image sent before, attached again with its thumbnail; nil when its preview is no image.
    init?(sent image: MessageImage) {
        guard let thumbnail = RowImage.decode(image.preview, maxPixelSize: RowImages.maxPixelSize) else { return nil }
        self.init(image: image, thumbnail: thumbnail)
    }
}
