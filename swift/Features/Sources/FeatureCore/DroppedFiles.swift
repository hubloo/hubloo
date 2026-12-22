import Foundation
import UniformTypeIdentifiers

/// DroppedFiles is what a drop, or the paperclip, brings a composer: the images it attaches to the
/// message, and the other files, folders included, it mentions in the text, as the agent reads them.
public struct DroppedFiles: Sendable, Equatable {
    /// The images, files or images themselves, in the order they came.
    public var images: [PastedImage]
    /// The other files, in the order they came.
    public var others: [URL]

    public init(images: [PastedImage] = [], others: [URL] = []) {
        self.images = images
        self.others = others
    }

    /// The files of urls: the images among them, and the others.
    public init(_ urls: [URL]) {
        let split = Attachments.split(urls)
        self.init(images: split.images.map(PastedImage.file), others: split.others)
    }

    /// The files themselves, images or not, those of the images first.
    public var fileURLs: [URL] {
        images.compactMap { if case .file(let url) = $0 { url } else { nil } } + others
    }

    /// The types of a drop that may bring a file or an image, a file first.
    public static let types: [UTType] = [.fileURL, .png, .jpeg, .heic, .gif, .webP, .tiff]

    /// Loads what the providers of a drop bring, in their order, and hands it to take; returns
    /// whether any provider may bring a file or an image, which accepts the drop.
    @MainActor
    public static func load(
        _ providers: [NSItemProvider], take: @escaping @MainActor (DroppedFiles) -> Void
    ) -> Bool {
        let candidates = providers.filter { provider in
            types.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        }
        guard !candidates.isEmpty else { return false }
        Task { @MainActor in
            var files = DroppedFiles()
            for provider in candidates {
                switch await item(from: provider) {
                case .image(let image): files.images.append(image)
                case .other(let url): files.others.append(url)
                case nil: break
                }
            }
            take(files)
        }
        return true
    }

    /// Item is what one provider of a drop brings.
    private enum Item {
        case image(PastedImage)
        case other(URL)
    }

    /// The item a provider brings: a file, an image or not, or the image itself.
    @MainActor
    private static func item(from provider: NSItemProvider) async -> Item? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            guard let url, url.isFileURL else { return nil }
            return PastedImage.isImage(url) ? .image(.file(url)) : .other(url)
        }
        guard let type = types.dropFirst().first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) })
        else { return nil }
        let data: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
        return data.map { .image(.data($0)) }
    }
}

#if canImport(AppKit)
    import AppKit

    extension DroppedFiles {
        /// Whether a dragged pasteboard brings files or images, read without their data, as a drag
        /// allows.
        public static func holds(_ pasteboard: NSPasteboard) -> Bool {
            pasteboard.types?.contains(.fileURL) == true || PasteboardImages.holds(pasteboard)
        }

        /// What a dropped pasteboard brings, nil when it holds neither file nor image: its files when
        /// it holds files, else the images themselves.
        public static func read(_ pasteboard: NSPasteboard) -> DroppedFiles? {
            guard pasteboard.types?.contains(.fileURL) == true else {
                return PasteboardImages.read(pasteboard, dropped: true).map { DroppedFiles(images: $0) }
            }
            let urls =
                pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
                ?? []
            return urls.isEmpty ? nil : DroppedFiles(urls)
        }
    }
#endif
