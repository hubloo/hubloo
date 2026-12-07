import Foundation

#if os(macOS)
    import AppKit
#endif

/// ImageCardContent is what an image card shows: one image, or a gallery of a few, each of which a
/// click opens large.
public struct ImageCardContent: Sendable, Hashable {
    /// Image is one image of an image card.
    public struct Image: Sendable, Hashable {
        /// What the image shows, in a few words; nil for nothing.
        public var caption: String?
        /// The name of its file, which VoiceOver says of an image without a caption.
        public var name: String
        /// Its width and height in pixels, as the service read them; zero when it could not, as for
        /// a HEIC file, and the card then waits for the image itself to know its shape.
        public var pixelWidth: Int
        public var pixelHeight: Int
        /// Where the image stands in the app: coming, drawn or lost.
        public var picture: Picture

        public init(caption: String? = nil, name: String, pixelWidth: Int = 0, pixelHeight: Int = 0, picture: Picture) {
            self.caption = caption
            self.name = name
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.picture = picture
        }
    }

    /// Picture is where the image of an image card stands in the app.
    public enum Picture: Sendable, Hashable {
        /// Its bytes are on their way: the card keeps its room and turns a spinner there.
        case loading
        /// Its bytes could not be fetched, or are no image the app decodes.
        case failed
        /// The image, decoded at the size the card draws it.
        case ready(RowImage)

        public static func == (lhs: Picture, rhs: Picture) -> Bool {
            switch (lhs, rhs) {
            case (.loading, .loading), (.failed, .failed): true
            case (.ready(let left), .ready(let right)): left === right
            default: false
            }
        }

        public func hash(into hasher: inout Hasher) {
            switch self {
            case .loading: hasher.combine(0)
            case .failed: hasher.combine(1)
            case .ready(let image): hasher.combine(ObjectIdentifier(image))
            }
        }
    }

    /// The images, in the order they are shown.
    public var images: [Image]

    public init(images: [Image]) {
        self.images = images
    }
}

#if os(macOS)
    extension ConversationLayouts {
        /// The body of an image card. A lone image stands whole under the title, as large as it is
        /// up to the width of the card and `imageLoneHeight` high, its caption in grey under it. A
        /// gallery lays its images in a grid of even columns, as many rows as needed to keep them
        /// balanced, each image whole in its cell, on the bottom of its row, its caption centred
        /// under it. A click on an image opens it large (`imageOpenCommand`); an image on its way
        /// keeps its room with a spinner, a lost one a grey sign. VoiceOver reads each image by its
        /// caption, or the name of its file.
        public static func imageBody(_ content: ImageCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            var result =
                content.images.count == 1
                ? ImageLayout.lone(content.images[0], width: width)
                : ImageLayout.gallery(content.images, width: width)
            result.accessibilityLabel = imageSpokenText(content, locale: locale)
            return result
        }

        /// The grey tag of the header of an image card: the size in pixels of a lone image ("1179 ×
        /// 2556"), or how many images a gallery holds ("3 images"); nil for a lone image whose size
        /// is unknown.
        public static func imageTag(_ content: ImageCardContent, locale: Locale) -> String? {
            if content.images.count > 1 {
                return LocalizedStringResource("\(content.images.count) images", table: "CardImage", bundle: #bundle)
                    .string(in: locale)
            }
            guard let image = content.images.first, image.pixelWidth > 0, image.pixelHeight > 0 else { return nil }
            let width = image.pixelWidth.formatted(.number.grouping(.never).locale(locale))
            let height = image.pixelHeight.formatted(.number.grouping(.never).locale(locale))
            return LocalizedStringResource("\(width) × \(height)", table: "CardImage", bundle: #bundle)
                .string(in: locale)
        }

        /// The longest side, in pixels, an image of a card of count images is decoded at: twice the
        /// most the card draws of it, so it stays sharp on a Retina screen, and never past 4096. A
        /// lone image whose size is unknown is taken as wide as a screenshot of a Mac.
        public static func imagePixelSize(pixelWidth: Int, pixelHeight: Int, count: Int) -> Int {
            if count > 1 { return Int((max(ImageLayout.cellMaximum, ImageLayout.rowHeight) * 2).rounded(.up)) }
            let aspect =
                pixelWidth > 0 && pixelHeight > 0 ? CGFloat(pixelWidth) / CGFloat(pixelHeight) : ImageLayout.wideAspect
            let longest = imageLoneHeight * max(aspect, 1) * 2
            return Int(min(longest, ImageLayout.largestDecode).rounded(.up))
        }

        /// The command a click on the image at index runs, which the element of the card opens large.
        public static func imageOpenCommand(_ index: Int) -> String { "\(imageOpenPrefix)\(index)" }

        /// The image a command of `imageOpenCommand` opens, nil for another command.
        public static func imageIndex(opening command: String) -> Int? {
            guard command.hasPrefix(imageOpenPrefix) else { return nil }
            return Int(command.dropFirst(imageOpenPrefix.count)).flatMap { $0 >= 0 ? $0 : nil }
        }

        /// The tallest a lone image stands, as the screenshot of a phone reads whole in it.
        static var imageLoneHeight: CGFloat { Zoom.current.points(280) }

        private static let imageOpenPrefix = "card/image/open/"

        /// What VoiceOver says of the body of an image card: a line per image, its caption or the
        /// name of its file, and whether it could not be shown.
        static func imageSpokenText(_ content: ImageCardContent, locale: Locale) -> String {
            content.images.map { image in
                let lost =
                    image.picture == .failed
                    ? LocalizedStringResource("unavailable", table: "CardImage", bundle: #bundle).string(in: locale)
                    : nil
                return AccessibilityText.sentence([image.spokenName, lost])
            }.joined(separator: "\n")
        }
    }

    extension ImageCardContent.Image {
        /// What names the image to VoiceOver: its caption, or the name of its file.
        var spokenName: String { trimmedCaption ?? name }

        /// The caption without the blanks around it, nil when nothing is left.
        var trimmedCaption: String? {
            guard let caption = caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty else {
                return nil
            }
            return caption
        }

        /// Its size in points, a pixel a point, as far as the card knows it: from the service, else
        /// from the image decoded; nil while neither tells.
        var naturalSize: CGSize? {
            if pixelWidth > 0, pixelHeight > 0 { return CGSize(width: pixelWidth, height: pixelHeight) }
            if case .ready(let image) = picture {
                return CGSize(width: max(image.image.width, 1), height: max(image.image.height, 1))
            }
            return nil
        }
    }

    /// ImageLayout lays out the images of an image card: a lone one, or a gallery.
    private enum ImageLayout {
        /// The narrowest a cell of a gallery is, before the gallery takes a row more.
        static var cellMinimum: CGFloat { Zoom.current.points(120) }
        /// The widest a cell of a gallery is, however wide the card.
        static var cellMaximum: CGFloat { Zoom.current.points(200) }
        /// The tallest a row of a gallery is.
        static var rowHeight: CGFloat { Zoom.current.points(220) }
        /// The shape taken for an image whose size is unknown: a screenshot of a Mac.
        static let wideAspect: CGFloat = 16 / 9
        /// The longest side an image is decoded at, in pixels.
        static let largestDecode: CGFloat = 4096

        /// A lone image, as large as it is within the width and `imageLoneHeight`, its caption under
        /// it.
        static func lone(_ image: ImageCardContent.Image, width: CGFloat) -> RowLayout {
            let box = CGSize(width: width, height: ConversationLayouts.imageLoneHeight)
            let size =
                image.naturalSize.map { fit($0, in: box) }
                ?? ConversationLayouts.messageImageSize(aspect: ImageLayout.wideAspect)
            var result = RowLayout(width: width, height: size.height)
            result.append(picture(image, index: 0, frame: CGRect(origin: .zero, size: size)))
            if let caption = image.trimmedCaption {
                let block = TextBlock(NativeText.label(caption, style: .text, color: .textSecondary), width: width)
                let top = size.height + Spacing.xs
                result.items.append(.text(block, origin: CGPoint(x: 0, y: top), clip: nil))
                result.height = top + block.size.height
            }
            return result
        }

        /// The images of a gallery in a grid of even columns: as many as the width holds, then
        /// spread over the rows so the last is never much shorter than the others.
        static func gallery(_ images: [ImageCardContent.Image], width: CGFloat) -> RowLayout {
            let gap = Spacing.s
            let fitting = max(Int((width + gap) / (cellMinimum + gap)), 1)
            let rows = (images.count + fitting - 1) / fitting
            let columns = max((images.count + rows - 1) / rows, 1)
            let cell = min(cellMaximum, ((width - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down))
            let hasCaptions = images.contains { $0.trimmedCaption != nil }
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            for start in stride(from: 0, to: images.count, by: columns) {
                if start > 0 { top += Spacing.m }
                let row = Array(images[start..<min(start + columns, images.count)])
                let height = rowHeight(row, cell: cell)
                var bottom = top + height
                for (offset, image) in row.enumerated() {
                    let left = CGFloat(offset) * (cell + gap)
                    let size =
                        image.naturalSize.map { fit($0, in: CGSize(width: cell, height: height)) }
                        ?? CGSize(width: cell, height: (cell * 3 / 4).rounded())
                    let frame = CGRect(
                        x: left + ((cell - size.width) / 2).rounded(), y: top + height - size.height,
                        width: size.width, height: size.height)
                    result.append(picture(image, index: start + offset, frame: frame))
                    if hasCaptions, let caption = image.trimmedCaption {
                        let block = TextBlock(
                            centred(caption), width: cell, maximumLines: 2, lineBreak: .byTruncatingTail)
                        let origin = CGPoint(x: left, y: top + height + Spacing.xxs)
                        result.items.append(.text(block, origin: origin, clip: nil))
                        bottom = max(bottom, origin.y + block.size.height)
                    }
                }
                top = bottom
            }
            result.height = top
            return result
        }

        /// The height of a row of a gallery: that of its tallest image at the width of a cell, up to
        /// `rowHeight`.
        private static func rowHeight(_ row: [ImageCardContent.Image], cell: CGFloat) -> CGFloat {
            let heights = row.map { image in
                image.naturalSize.map { fit($0, in: CGSize(width: cell, height: rowHeight)).height }
                    ?? (cell * 3 / 4).rounded()
            }
            return heights.max() ?? 0
        }

        /// What stands in frame for an image: the image, which a click opens, or the spinner of an
        /// image on its way, or the grey sign of one lost, on the card itself.
        private static func picture(_ image: ImageCardContent.Image, index: Int, frame: CGRect) -> RowLayout {
            var result = RowLayout(width: frame.maxX, height: frame.maxY)
            switch image.picture {
            case .ready(let decoded):
                result.items.append(.image(decoded, frame: frame, radius: Radius.tight, fit: .fill))
                result.hits.append(
                    RowHit(
                        frame, action: .command(ConversationLayouts.imageOpenCommand(index)), label: image.spokenName))
            case .loading:
                let side = IconSize.small.points
                let spinner = CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
                result.items.append(.spinner(spinner, color: .textSecondary))
            case .failed:
                let side = IconSize.medium.slot
                let sign = CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
                result.items.append(.symbol(.alert, frame: sign, size: .medium, color: .textSecondary, rotation: 0))
            }
            return result
        }

        /// The size natural takes in box: whole, never larger than it is, its sides whole points.
        private static func fit(_ natural: CGSize, in box: CGSize) -> CGSize {
            let scale = min(1, box.width / natural.width, box.height / natural.height)
            return CGSize(
                width: max((natural.width * scale).rounded(), 1), height: max((natural.height * scale).rounded(), 1))
        }

        /// A caption of a gallery, grey, centred under its image.
        private static func centred(_ caption: String) -> NSAttributedString {
            let text = NSMutableAttributedString(
                attributedString: NativeText.label(caption, style: .subtitle, color: .textSecondary))
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
            return text
        }
    }
#endif
