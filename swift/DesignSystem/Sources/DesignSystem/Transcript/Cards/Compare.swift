#if os(macOS)
    import AppKit

    /// CompareCardContent is what a compare card shows: two images of the same size side by side,
    /// what a change starts from and what it gives, and what changed between them. It holds the
    /// images decoded, so it lives on the Mac alone, as the rows that draw it.
    public struct CompareCardContent: Sendable, Hashable {
        /// Side is one of the two images of a comparison.
        public struct Side: Sendable, Hashable {
            /// What the image shows, in a few words, as the agent named it ("main"); nil names it by
            /// its place, "Before" or "After".
            public var label: String?
            /// The image, decoded at the size `ConversationLayouts.compareImagePixels` gives; nil
            /// while it comes, or when it could not come.
            public var image: RowImage?
            /// Whether the image could not come: the side shows it missing rather than to come.
            public var isMissing: Bool

            public init(label: String? = nil, image: RowImage? = nil, isMissing: Bool = false) {
                self.label = label
                self.image = image
                self.isMissing = isMissing
            }

            // An image is decoded once and kept, so the same image is the same object.
            public static func == (lhs: Side, rhs: Side) -> Bool {
                lhs.label == rhs.label && lhs.image === rhs.image && lhs.isMissing == rhs.isMissing
            }

            public func hash(into hasher: inout Hasher) {
                hasher.combine(label)
                hasher.combine(image.map(ObjectIdentifier.init))
                hasher.combine(isMissing)
            }
        }

        /// The image the change starts from, drawn first.
        public var before: Side
        /// The image the change gives, drawn second.
        public var after: Side
        /// What changed between the two, in plain text; nil for nothing.
        public var caption: String?
        /// The width over the height of the two images, as their size in pixels gives it; nil when
        /// the size is not known, and the images take the shape of the first one decoded.
        public var aspect: CGFloat?

        public init(before: Side, after: Side, caption: String? = nil, aspect: CGFloat? = nil) {
            self.before = before
            self.after = after
            self.caption = caption
            self.aspect = aspect
        }
    }

    extension ConversationLayouts {
        /// The body of a compare card: its caption under the title, then its two images side by
        /// side, the one the change starts from first, each named above it in grey, by the label of
        /// the agent or by its place. The two take one box, as wide as half the body at most and
        /// as tall as three quarters of its width at most, in the shape of the images, so a pixel of
        /// one stands beside the same pixel of the other. A click on an image runs
        /// `compareLookCommand` of its place. An image still to come leaves its box faintly filled;
        /// one that could not come shows the alert symbol in it. VoiceOver reads it as
        /// `compareSpokenText`.
        public static func compareBody(_ content: CompareCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            var result = CompareLayout(content, width: width, locale: locale).layout()
            result.accessibilityLabel = compareSpokenText(content, locale: locale)
            return result
        }

        /// The longest side, in pixels, the images of a compare card laid out at width are drawn at
        /// on a Retina screen, which the card asks its images at (`CardAssets.image(_:maxPixelSize:)`):
        /// twice the longest side of their box. An unknown aspect takes the largest box an image may
        /// get.
        public static func compareImagePixels(aspect: CGFloat?, cardWidth: CGFloat) -> Int {
            let body = cardBodyWidth(cardWidth)
            let box = CompareLayout.box(aspect: aspect, width: body)
            let longest =
                aspect == nil ? max(box.width, CompareLayout.tallest(width: body)) : max(box.width, box.height)
            return Int((longest * 2).rounded(.up))
        }

        /// The command a click on an image of a compare card runs, index 0 for the image the change
        /// starts from, 1 for the other: the element shows them in Quick Look, that one first.
        public static func compareLookCommand(_ index: Int) -> String {
            "card/compare/look/\(index)"
        }

        /// What VoiceOver says of the body of a compare card, in place of its texts: its caption,
        /// then a line per image, its place, its label and, when it could not come, that it is not
        /// available.
        private static func compareSpokenText(_ content: CompareCardContent, locale: Locale) -> String {
            let missing = LocalizedStringResource("image not available", table: "CardCompare", bundle: #bundle)
            let sides = [(content.before, CompareLayout.place(.before)), (content.after, CompareLayout.place(.after))]
            let lines = sides.map { side, place in
                AccessibilityText.sentence([
                    place.string(in: locale), side.trimmedLabel, side.isMissing ? missing.string(in: locale) : nil,
                ])
            }
            return ([content.trimmedCaption].compactMap { $0 } + lines).joined(separator: "\n")
        }
    }

    extension CompareCardContent {
        /// The caption without the blanks around it, nil when nothing is left.
        var trimmedCaption: String? { caption.flatMap(Self.trimmed) }

        static func trimmed(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    extension CompareCardContent.Side {
        /// The label without the blanks around it, nil when nothing is left.
        var trimmedLabel: String? { label.flatMap(CompareCardContent.trimmed) }
    }

    /// CompareLayout lays out the body of a compare card: the caption, the names of the images and
    /// the images in their box.
    private struct CompareLayout {
        /// The two places of an image in a comparison.
        enum Place {
            case before
            case after
        }

        let content: CompareCardContent
        let width: CGFloat
        let locale: Locale

        /// The share of the width of the body the images take at most in height, so a tall
        /// screenshot keeps the card within a screen.
        private static let tallestShare: CGFloat = 0.75
        /// The shape of the box while neither the size of the images nor an image is known: that of
        /// a window.
        private static let defaultAspect: CGFloat = 4 / 3

        init(_ content: CompareCardContent, width: CGFloat, locale: Locale) {
            self.content = content
            self.width = width
            self.locale = locale
        }

        /// The word an image is named by in its place when the agent gave it no label.
        static func place(_ place: Place) -> LocalizedStringResource {
            switch place {
            case .before: LocalizedStringResource("Before", table: "CardCompare", bundle: #bundle)
            case .after: LocalizedStringResource("After", table: "CardCompare", bundle: #bundle)
            }
        }

        /// The most a box laid out in a body of width is tall.
        static func tallest(width: CGFloat) -> CGFloat {
            (width * tallestShare).rounded(.down)
        }

        /// The box of each image in a body of width: half of it less the gap, in the shape of aspect,
        /// no taller than `tallest`; that of the default aspect when aspect is nil.
        static func box(aspect: CGFloat?, width: CGFloat) -> CGSize {
            let aspect = aspect.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? defaultAspect
            let column = max(((width - Spacing.s) / 2).rounded(.down), 1)
            let ceiling = max(tallest(width: width), 1)
            let height = column / aspect
            if height <= ceiling { return CGSize(width: column, height: max(height.rounded(), 1)) }
            return CGSize(width: max((ceiling * aspect).rounded(), 1), height: ceiling)
        }

        func layout() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            if let caption = content.trimmedCaption {
                let block = TextBlock(NativeText.label(caption, style: .text), width: width)
                result.items.append(.text(block, origin: .zero, clip: nil))
                top = block.size.height + Spacing.xs
            }
            let aspect = content.aspect ?? (content.before.image ?? content.after.image)?.aspect
            let box = Self.box(aspect: aspect, width: width)
            let sides = [(content.before, Place.before), (content.after, Place.after)]
            let names = sides.map { side, place in
                TextBlock(
                    NativeText.label(
                        side.trimmedLabel ?? Self.place(place).string(in: locale), style: .subtitle,
                        color: .textSecondary),
                    width: box.width, maximumLines: 1, lineBreak: .byTruncatingTail, selectable: false)
            }
            let nameHeight = names.map(\.size.height).max() ?? 0
            let imageTop = top + nameHeight + Spacing.xxs
            for (index, (side, _)) in sides.enumerated() {
                let left = CGFloat(index) * (box.width + Spacing.s)
                result.items.append(.text(names[index], origin: CGPoint(x: left, y: top), clip: nil))
                let frame = CGRect(x: left, y: imageTop, width: box.width, height: box.height)
                result.items += picture(side, in: frame)
                if side.image != nil {
                    let name = names[index].text.string
                    let label = LocalizedStringResource(
                        "Show \(name) in Quick Look", table: "CardCompare", bundle: #bundle)
                    result.hits.append(
                        RowHit(
                            frame, action: .command(ConversationLayouts.compareLookCommand(index)),
                            label: label.string(in: locale)))
                }
            }
            result.height = imageTop + box.height
            return result
        }

        /// What an image draws in its frame: the image whole, else the faint box it comes into, with
        /// the alert symbol when it could not come.
        private func picture(_ side: CompareCardContent.Side, in frame: CGRect) -> [DrawItem] {
            if let image = side.image {
                return [.image(image, frame: frame, radius: Radius.tight, fit: .fit)]
            }
            var items: [DrawItem] = [.fill(frame, radius: Radius.tight, color: .fill)]
            if side.isMissing {
                items.append(.symbol(.alert, frame: frame, size: .medium, color: .textSecondary, rotation: 0))
            }
            return items
        }
    }
#endif
