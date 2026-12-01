import Foundation
import Kit

/// The images attached to the message: pasted, dropped or picked, prepared for the service away
/// from the main thread, then shown as chips until the message goes.
extension ComposerModel {
    /// Prepares images and attaches those ImageIO reads, in their order, after those attached
    /// already, as far as a message holds them (`MessageImage.Limits`).
    public func attach(_ pasted: [PastedImage]) {
        guard !pasted.isEmpty else { return }
        preparingImages += 1
        let preparation = Task { [weak self] in
            let prepared = await Self.prepare(pasted)
            guard let self else { return }
            for image in prepared where MessageImage.fit(images.map(\.image) + [image.image]) {
                images.append(image)
            }
            preparingImages -= 1
        }
        preparations.append(preparation)
    }

    /// Takes an image out of the message.
    public func removeImage(_ id: AttachedImage.ID) {
        images.removeAll { $0.id == id }
        if sendFailed && !canSend { sendFailed = false }
    }

    /// Returns once the images pasted so far are prepared and attached.
    func imagesPrepared() async {
        while !preparations.isEmpty {
            let waiting = preparations
            preparations = []
            for preparation in waiting { await preparation.value }
        }
    }

    /// The images of pasted ready for the service, decoded and encoded away from the main thread.
    private nonisolated static func prepare(_ pasted: [PastedImage]) async -> [AttachedImage] {
        await Task.detached(priority: .userInitiated) { pasted.compactMap { $0.prepared() } }.value
    }
}
