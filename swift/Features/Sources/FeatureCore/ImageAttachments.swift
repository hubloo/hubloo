import CoreGraphics
import DesignSystem
import Foundation
import Kit
import Observation
import UniformTypeIdentifiers

/// PastedImage is an image the user pasted, dropped or picked, before a composer prepares it: its
/// bytes, read from the pasteboard at once since it may change, or the file that holds it.
public enum PastedImage: Sendable, Equatable {
    case data(Data)
    case file(URL)

    /// The image ready for the service and its thumbnail, a preview of an image or not; nil when it
    /// is no image ImageIO reads.
    func prepared(isPreview: Bool = false) -> AttachedImage? {
        let image: MessageImage? =
            switch self {
            case .data(let data): ImagePreparation.prepare(data)
            case .file(let url): ImagePreparation.prepare(contentsOf: url)
            }
        guard let image, let thumbnail = RowImage.decode(image.preview, maxPixelSize: RowImages.maxPixelSize) else {
            return nil
        }
        return AttachedImage(image: image, thumbnail: thumbnail, isPreview: isPreview)
    }

    /// Whether a file is an image, by its type.
    public static func isImage(_ url: URL) -> Bool {
        let type =
            (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .image) ?? false
    }
}

/// AttachedImage is an image attached to the message a composer writes: ready for the service,
/// with the thumbnail its chip shows.
public struct AttachedImage: Identifiable, Sendable, Equatable {
    public let image: MessageImage
    public let thumbnail: RowImage
    /// Whether it is the preview the service kept of an image, brought back by an edit: it is sent
    /// at the size of the preview.
    public let isPreview: Bool

    public init(image: MessageImage, thumbnail: RowImage, isPreview: Bool = false) {
        self.image = image
        self.thumbnail = thumbnail
        self.isPreview = isPreview
    }

    public var id: UUID { image.id }

    public static func == (lhs: AttachedImage, rhs: AttachedImage) -> Bool {
        lhs.image == rhs.image
    }
}

/// ImageAttachments holds the images attached to the message a composer writes: pasted, dropped or
/// picked, prepared for the service away from the main thread, then shown as chips until the
/// message goes.
@MainActor @Observable
public final class ImageAttachments {
    /// The images attached, in the order they came.
    public private(set) var images: [AttachedImage] = []
    /// The number of pastes or drops of images still being prepared.
    public private(set) var preparing = 0
    /// The preparations under way, which a send waits for.
    @ObservationIgnored private var preparations: [Task<Void, Never>] = []

    public init() {}

    /// Whether it holds an image, or one being prepared.
    public var holdsAny: Bool { !images.isEmpty || preparing > 0 }

    /// Prepares images and attaches those ImageIO reads, in their order, after those attached
    /// already, as far as a message holds them (`MessageImage.Limits`); previews when they are the
    /// previews the service kept of images.
    public func attach(_ pasted: [PastedImage], asPreviews: Bool = false) {
        guard !pasted.isEmpty else { return }
        preparing += 1
        let preparation = Task { [weak self] in
            let prepared = await Self.prepare(pasted, asPreviews: asPreviews)
            guard let self else { return }
            for image in prepared where MessageImage.fit(images.map(\.image) + [image.image]) {
                images.append(image)
            }
            preparing -= 1
        }
        preparations.append(preparation)
    }

    /// Takes an image out of the message.
    public func remove(_ id: AttachedImage.ID) {
        images.removeAll { $0.id == id }
    }

    /// Takes images out of the message, as it goes.
    public func remove(_ gone: [AttachedImage]) {
        images.removeAll { gone.contains($0) }
    }

    /// Puts back, before those attached since, the images of a message that did not go through.
    public func restore(_ back: [AttachedImage]) {
        images = back + images.filter { !back.contains($0) }
    }

    /// Returns once the images attached so far are prepared.
    public func prepared() async {
        while !preparations.isEmpty {
            let waiting = preparations
            preparations = []
            for preparation in waiting { await preparation.value }
        }
    }

    /// The images of pasted ready for the service, decoded and encoded away from the main thread.
    private nonisolated static func prepare(_ pasted: [PastedImage], asPreviews: Bool) async -> [AttachedImage] {
        await Task.detached(priority: .userInitiated) {
            pasted.compactMap { $0.prepared(isPreview: asPreviews) }
        }.value
    }
}

/// SendFailure is why a message did not go through, which its composer says.
public enum SendFailure: Sendable, Equatable {
    /// The service did not take it, or could not be reached.
    case notSent
    /// The service refused one of its images.
    case imageRefused
    /// The keys of the machine failed their checks: the secrets of the settings, and the message
    /// with them, stayed in the app (docs/remote.md, Sealed secrets).
    case keysUnproven

    /// The failure an error of a send stands for.
    public init(_ error: any Error) {
        if let error = error as? RemoteMachineError, Self.unprovenKeys.contains(error) {
            self = .keysUnproven
        } else {
            self = (error as? APIError)?.code == MessageImage.refusedCode ? .imageRefused : .notSent
        }
    }

    /// The errors of a machine whose keys are not those the app pinned, or do not vouch for each other.
    private static let unprovenKeys: Set<RemoteMachineError> = [
        .serverKeyMismatch, .serverProofMismatch, .invalidServerKeys,
    ]

    /// What the composer says of it.
    public var text: String {
        switch self {
        case .notSent: String(localized: "Message not sent", bundle: #bundle)
        case .imageRefused: String(localized: "An image cannot be sent", bundle: #bundle)
        case .keysUnproven: String(localized: "The machine’s keys could not be verified", bundle: #bundle)
        }
    }
}

/// Attachments takes the files the paperclip picked: the images go with the message, the others
/// are mentioned in the text, as the agent reads them.
public enum Attachments {
    /// The images among urls, and the other files, each in their order.
    public static func split(_ urls: [URL]) -> (images: [URL], others: [URL]) {
        (urls.filter(PastedImage.isImage), urls.filter { !PastedImage.isImage($0) })
    }

    /// The text with an "@path" per file after it, separated by spaces.
    public static func appending(_ paths: [String], to text: String) -> String {
        guard !paths.isEmpty else { return text }
        let mentions = paths.map { "@" + $0 }.joined(separator: " ")
        let separator = text.isEmpty || text.hasSuffix(" ") || text.hasSuffix("\n") ? "" : " "
        return text + separator + mentions + " "
    }
}

#if canImport(AppKit)
    import AppKit

    /// PasteboardImages reads the images of a pasteboard a composer takes: image files, or images
    /// themselves. A paste whose source prefers text, as a table copied with a picture of its cells,
    /// is left to the text; a drop that holds an image is the image, which the user dragged.
    public enum PasteboardImages {
        /// Whether the types of a dragged pasteboard hold images a composer takes, read without
        /// their data, as a drag allows.
        public static func holds(_ pasteboard: NSPasteboard) -> Bool {
            if let files = files(in: pasteboard) { return !files.isEmpty }
            return pasteboard.pasteboardItems?.contains { item in
                ComposerImageTypes.images.contains(where: item.types.contains)
            } ?? false
        }

        /// The images of a pasted or dropped pasteboard, nil when it holds none a composer takes:
        /// image files when it holds files, else an image per item that holds one, when the source of
        /// a paste prefers images to text.
        public static func read(_ pasteboard: NSPasteboard, dropped: Bool = false) -> [PastedImage]? {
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

    extension ComposerImages {
        /// The images of a paste or a drop on the text of a composer, which attachments take.
        @MainActor
        public static func attaching(to attachments: ImageAttachments) -> ComposerImages {
            ComposerImages(
                holds: PasteboardImages.holds,
                paste: { take(PasteboardImages.read($0), into: attachments) },
                drop: { take(PasteboardImages.read($0, dropped: true), into: attachments) })
        }

        @MainActor
        private static func take(_ images: [PastedImage]?, into attachments: ImageAttachments) -> Bool {
            guard let images else { return false }
            attachments.attach(images)
            return true
        }
    }
#endif

/// DroppedImages reads the images dropped on a composer out of its text: image files, or images
/// themselves, as a browser drags them.
public enum DroppedImages {
    /// The types of a drop that may hold an image, a file first.
    public static let types: [UTType] = [.fileURL, .png, .jpeg, .heic, .gif, .webP, .tiff]

    /// Loads the images of the providers of a drop, in their order, and hands them to attach;
    /// returns whether any provider may hold one, which accepts the drop.
    @MainActor
    public static func load(
        _ providers: [NSItemProvider], attach: @escaping @MainActor ([PastedImage]) -> Void
    ) -> Bool {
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
