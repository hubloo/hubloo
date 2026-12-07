#if os(macOS)
    import AppKit
    import Observation

    /// DeckPresentedImages holds the images of a deck its window presents: those of the slide shown
    /// and of the slides on either side of it alone, decoded away from the main thread at the size
    /// of the screen the window stands on. A step lets go of the images of the slides it leaves and
    /// decodes those of the slide it brings beside the one shown, so the next step finds its image
    /// decoded already: a deck of thirty large images holds three. An image that gives nothing to
    /// decode draws missing, and is not asked again.
    @MainActor
    @Observable
    public final class DeckPresentedImages {
        /// Decodes the image of the asset assetID at most pixels on its long edge; nil when it has
        /// none to give. It runs away from the main thread.
        public typealias Decode = @Sendable (_ assetID: String, _ pixels: Int) -> RowImage?

        /// The deck presented, its slides without their images: the images it holds are drawn in.
        public let content: DeckCardContent
        /// The longest edge the images are decoded at.
        public private(set) var pixels: Int
        /// The images held, by the id of their asset.
        private(set) var images: [String: RowImage] = [:]
        /// The images that gave nothing to decode, by the id of their asset.
        private(set) var failed: Set<String> = []
        private let decoder: Decode
        /// The decodes under way, by the id of their asset.
        @ObservationIgnored private var decoding: [String: Task<Void, Never>] = [:]
        /// The slide the window shows.
        @ObservationIgnored private var shown: Int

        /// The images of content, decoded at pixels by decode; none is decoded before `show(_:)`.
        public init(_ content: DeckCardContent, pixels: Int, decode: @escaping Decode) {
            var bare = content
            for index in bare.slides.indices { bare.slides[index].picture?.image = nil }
            self.content = bare
            self.pixels = Self.clamped(pixels)
            decoder = decode
            shown = content.shown
        }

        /// The slides whose images a window showing the slide shown of a deck of count slides holds:
        /// the one shown, then the one after it, which a step most often brings, then the one before.
        public nonisolated static func kept(around shown: Int, count: Int) -> [Int] {
            [shown, shown + 1, shown - 1].filter { (0..<count).contains($0) }
        }

        /// The longest edge of a screen of size points at scale pixels a point, capped at the most an
        /// image of a card is decoded at: a slide is never drawn larger than its screen.
        public nonisolated static func pixels(screen size: CGSize, scale: CGFloat) -> Int {
            let edge = (max(size.width, size.height) * scale).rounded(.up)
            guard edge.isFinite else { return RowImage.maximumPixelSize }
            return clamped(Int(min(edge, CGFloat(RowImage.maximumPixelSize))))
        }

        /// The longest edge of screen in pixels, with its backing scale; the largest an image is
        /// decoded at for no screen.
        public nonisolated static func pixels(of screen: NSScreen?) -> Int {
            guard let screen else { return RowImage.maximumPixelSize }
            return pixels(screen: screen.frame.size, scale: screen.backingScaleFactor)
        }

        /// Holds the images of the slides around the slide at index, lets go of the others, and
        /// decodes those it does not hold yet, the slide shown first.
        public func show(_ index: Int) {
            shown = index
            let wanted = wantedIDs()
            for id in images.keys where !wanted.contains(id) { images[id] = nil }
            for (id, task) in decoding where !wanted.contains(id) {
                task.cancel()
                decoding[id] = nil
            }
            for (order, id) in wanted.enumerated() where images[id] == nil && decoding[id] == nil {
                load(id, priority: order == 0 ? .userInitiated : .utility)
            }
        }

        /// Decodes the images held again at pixels, as the window moves to a screen of another size.
        public func decode(at pixels: Int) {
            let pixels = Self.clamped(pixels)
            guard pixels != self.pixels else { return }
            self.pixels = pixels
            for task in decoding.values { task.cancel() }
            decoding = [:]
            images = [:]
            show(shown)
        }

        /// The slide at index, its image drawn in once decoded, or missing once it gave nothing to
        /// decode; nil past the deck.
        public func slide(_ index: Int) -> DeckCardContent.Slide? {
            guard content.slides.indices.contains(index) else { return nil }
            var slide = content.slides[index]
            if let id = slide.picture?.id {
                slide.picture?.image = images[id]
                if failed.contains(id) { slide.picture?.isMissing = true }
            }
            return slide
        }

        /// Waits for the decodes under way: the window opens on the slide shown once its image is
        /// there.
        public func decoded() async {
            while let task = decoding.values.first {
                await task.value
            }
        }

        /// The ids of the images of the slides kept around the slide shown, the one shown first.
        private func wantedIDs() -> [String] {
            var ids: [String] = []
            for index in Self.kept(around: shown, count: content.slides.count) {
                guard let picture = content.slides[index].picture, !picture.isMissing, !failed.contains(picture.id),
                    !ids.contains(picture.id)
                else { continue }
                ids.append(picture.id)
            }
            return ids
        }

        /// Decodes the image of id away from the main thread, then holds it, unless a step let go
        /// of it meanwhile; an image that gives nothing is marked failed.
        private func load(_ id: String, priority: TaskPriority) {
            let pixels = pixels
            let decoder = decoder
            decoding[id] = Task { [weak self] in
                let image = await Task.detached(priority: priority) { decoder(id, pixels) }.value
                guard let self, !Task.isCancelled else { return }
                decoding[id] = nil
                if let image { images[id] = image } else { failed.insert(id) }
            }
        }

        private nonisolated static func clamped(_ pixels: Int) -> Int {
            min(max(pixels, 1), RowImage.maximumPixelSize)
        }
    }
#endif
