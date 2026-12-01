import CoreGraphics
import DesignSystem
import Foundation
import Kit
import UniformTypeIdentifiers

/// PastedImage is an image the user pasted, dropped or picked, before the composer prepares it:
/// its bytes, read from the pasteboard at once since it may change, or the file that holds it.
public enum PastedImage: Sendable, Equatable {
    case data(Data)
    case file(URL)

    /// The image ready for the service and its thumbnail; nil when it is no image ImageIO reads.
    func prepared() -> AttachedImage? {
        let image: MessageImage? =
            switch self {
            case .data(let data): ImagePreparation.prepare(data)
            case .file(let url): ImagePreparation.prepare(contentsOf: url)
            }
        guard let image, let thumbnail = RowImage.decode(image.preview, maxPixelSize: RowImages.maxPixelSize) else {
            return nil
        }
        return AttachedImage(image: image, thumbnail: thumbnail)
    }

    /// Whether a file is an image, by its type.
    static func isImage(_ url: URL) -> Bool {
        let type =
            (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .image) ?? false
    }
}

/// AttachedImage is an image attached to the message the composer writes: ready for the service,
/// with the thumbnail its chip shows.
public struct AttachedImage: Identifiable, Sendable, Equatable {
    public let image: MessageImage
    public let thumbnail: RowImage

    public var id: UUID { image.id }

    public static func == (lhs: AttachedImage, rhs: AttachedImage) -> Bool {
        lhs.image == rhs.image
    }
}

#if canImport(AppKit)
    import AppKit

    /// PasteboardImages reads the images of a pasteboard the composer takes: image files, or images
    /// themselves. A paste whose source prefers text, as a table copied with a picture of its cells,
    /// is left to the text; a drop that holds an image is the image, which the user dragged.
    enum PasteboardImages {
        /// Whether the types of a dragged pasteboard hold images the composer takes, read without
        /// their data, as a drag allows.
        @MainActor
        static func holds(_ pasteboard: NSPasteboard) -> Bool {
            if let files = files(in: pasteboard) { return !files.isEmpty }
            return pasteboard.pasteboardItems?.contains { item in
                ComposerImageTypes.images.contains(where: item.types.contains)
            } ?? false
        }

        /// The images of a pasted or dropped pasteboard, nil when it holds none the composer takes:
        /// image files when it holds files, else an image per item that holds one, when the source of
        /// a paste prefers images to text.
        @MainActor
        static func read(_ pasteboard: NSPasteboard, dropped: Bool = false) -> [PastedImage]? {
            if let files = files(in: pasteboard) {
                return files.isEmpty ? nil : files.map(PastedImage.file)
            }
            let items = pasteboard.pasteboardItems ?? []
            guard dropped || prefersImage(items.first?.types ?? []) else { return nil }
            let images = items.compactMap { item -> PastedImage? in
                guard let type = ComposerImageTypes.images.first(where: item.types.contains),
                    let data = item.data(forType: type)
                else { return nil }
                return .data(data)
            }
            return images.isEmpty ? nil : images
        }

        /// The image files of pasteboard, nil when it holds no file: a file copied in the Finder also
        /// carries the picture of its icon, which is not the image.
        @MainActor
        private static func files(in pasteboard: NSPasteboard) -> [URL]? {
            guard pasteboard.types?.contains(.fileURL) == true else { return nil }
            let urls =
                pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
                ?? []
            return urls.filter(PastedImage.isImage)
        }

        /// Whether a source listing types, its favorite first, prefers an image to text.
        private static func prefersImage(_ types: [NSPasteboard.PasteboardType]) -> Bool {
            let first = types.first { $0 == .string || ComposerImageTypes.images.contains($0) }
            return first.map { $0 != .string } ?? false
        }
    }
#endif

/// DroppedImages reads the images dropped on the composer out of its text: image files, or images
/// themselves, as a browser drags them.
enum DroppedImages {
    /// The types of a drop that may hold an image, a file first.
    static let types: [UTType] = [.fileURL, .png, .jpeg, .heic, .gif, .webP, .tiff]

    /// Loads the images of the providers of a drop, in their order, and hands them to attach;
    /// returns whether any provider may hold one, which accepts the drop.
    @MainActor
    static func load(_ providers: [NSItemProvider], attach: @escaping @MainActor ([PastedImage]) -> Void) -> Bool {
        let candidates = providers.filter { provider in
            types.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        }
        guard !candidates.isEmpty else { return false }
        Task { @MainActor in
            var images: [PastedImage] = []
            for provider in candidates {
                if let image = await image(from: provider) { images.append(image) }
            }
            attach(images)
        }
        return true
    }

    /// The image a provider holds: a file that is an image, or the image itself.
    @MainActor
    private static func image(from provider: NSItemProvider) async -> PastedImage? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            guard let url, url.isFileURL, PastedImage.isImage(url) else { return nil }
            return .file(url)
        }
        guard let type = types.dropFirst().first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) })
        else { return nil }
        let data: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
        return data.map(PastedImage.data)
    }
}
