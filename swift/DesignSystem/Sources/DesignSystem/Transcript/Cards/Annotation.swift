import Foundation

#if os(macOS)
    import AppKit
    import ImageIO
#endif

/// AnnotationShape is what a mark drawn on the image of an annotation card is, and the tool of the
/// editor that draws it.
public enum AnnotationShape: Sendable, Hashable, CaseIterable {
    /// A rectangle around a zone, dragged from one corner to the other.
    case box
    /// An arrow pointing at a place, dragged from its tail to its head.
    case arrow
    /// A line drawn by hand.
    case pen
    /// Words written on the image, from the point clicked.
    case text

    /// The name of the tool that draws the shape, in the language of locale.
    public func title(locale: Locale) -> String {
        let resource: LocalizedStringResource =
            switch self {
            case .box: LocalizedStringResource("Box", table: "CardAnnotation", bundle: #bundle)
            case .arrow: LocalizedStringResource("Arrow", table: "CardAnnotation", bundle: #bundle)
            case .pen: LocalizedStringResource("Pen", table: "CardAnnotation", bundle: #bundle)
            case .text: LocalizedStringResource("Text", table: "CardAnnotation", bundle: #bundle)
            }
        return resource.string(in: locale)
    }

    /// How the tool draws, which the editor says while the tool is picked and no mark is selected.
    func hint(locale: Locale) -> String {
        let resource: LocalizedStringResource =
            switch self {
            case .box: LocalizedStringResource("Drag to frame a zone", table: "CardAnnotation", bundle: #bundle)
            case .arrow: LocalizedStringResource("Drag to point at a place", table: "CardAnnotation", bundle: #bundle)
            case .pen: LocalizedStringResource("Drag to draw", table: "CardAnnotation", bundle: #bundle)
            case .text: LocalizedStringResource("Click where the words go", table: "CardAnnotation", bundle: #bundle)
            }
        return resource.string(in: locale)
    }
}

/// AnnotationMark is one mark drawn on the image of an annotation card.
public struct AnnotationMark: Sendable, Hashable {
    /// What the mark draws.
    public var shape: AnnotationShape
    /// Where it lies, in pixels of the image from its top left corner: two opposite corners of a
    /// box, the tail then the head of an arrow, the points of a line in the order they were drawn,
    /// and the top left corner of words.
    public var points: [CGPoint]
    /// What the user wrote: the words a text writes on the image, what they say of the zone of any
    /// other mark; empty for nothing.
    public var note: String

    public init(shape: AnnotationShape, points: [CGPoint], note: String = "") {
        self.shape = shape
        self.points = points
        self.note = note
    }

    public static func == (lhs: AnnotationMark, rhs: AnnotationMark) -> Bool {
        lhs.shape == rhs.shape && lhs.note == rhs.note && lhs.points == rhs.points
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(shape)
        hasher.combine(note)
        for point in points {
            hasher.combine(point.x)
            hasher.combine(point.y)
        }
    }

    /// The note without the blanks around it, nil when nothing is left.
    var trimmedNote: String? {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// AnnotationCardContent is what an annotation card shows: the image the agent asks the user to
/// mark up, and the marks drawn on it.
public struct AnnotationCardContent: Sendable, Hashable {
    /// The size of the image in pixels, which the marks are placed in: the card keeps the room of
    /// the image before the image arrives. Zero when the service could not measure it.
    public var pixelSize: CGSize
    /// The image, decoded at the size it is drawn (`ConversationLayouts.annotationPixelBound`); nil
    /// until it arrives, or when it cannot be fetched.
    public var image: RowImage?
    /// The marks, in the order they were drawn, which numbers them from 1.
    public var marks: [AnnotationMark]
    /// Whether the card waits for marks the reader has not started drawing: under its image, it
    /// says how to start.
    public var invitesMarks: Bool

    public init(pixelSize: CGSize, image: RowImage? = nil, marks: [AnnotationMark] = [], invitesMarks: Bool = false) {
        self.pixelSize = pixelSize
        self.image = image
        self.marks = marks
        self.invitesMarks = invitesMarks
    }

    public static func == (lhs: AnnotationCardContent, rhs: AnnotationCardContent) -> Bool {
        lhs.pixelSize.width == rhs.pixelSize.width && lhs.pixelSize.height == rhs.pixelSize.height
            && lhs.image === rhs.image && lhs.marks == rhs.marks && lhs.invitesMarks == rhs.invitesMarks
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(pixelSize.width)
        hasher.combine(pixelSize.height)
        hasher.combine(image.map(ObjectIdentifier.init))
        hasher.combine(marks)
        hasher.combine(invitesMarks)
    }
}

/// AnnotationLimits are the most an answer of an annotation card holds, as the service checks it.
public enum AnnotationLimits {
    /// The most marks an answer holds.
    public static let marks = 20
    /// The most points a line drawn by hand holds.
    public static let penPoints = 500
    /// The most characters the note of a mark holds.
    public static let note = 500
}

#if os(macOS)
    extension ConversationLayouts {
        /// The tallest the image of an annotation card is drawn.
        static var annotationImageHeight: CGFloat { Zoom.current.points(360) }

        /// The size, in points, the image of pixelSize takes in a body of width: as wide as the body,
        /// no taller than `annotationImageHeight`, never larger than a point a pixel, its corners on
        /// whole points. An image of an unknown size takes a box of 16 by 10.
        public static func annotationImageSize(pixelSize: CGSize, width: CGFloat) -> CGSize {
            let width = floor(max(width, 1))
            let tallest = floor(annotationImageHeight)
            guard pixelSize.width > 0, pixelSize.height > 0 else {
                return CGSize(width: width, height: min(floor(width * 10 / 16), tallest))
            }
            let scale = min(width / pixelSize.width, tallest / pixelSize.height, 1)
            return CGSize(
                width: max(min((pixelSize.width * scale).rounded(), width), 1),
                height: max(min((pixelSize.height * scale).rounded(), tallest), 1))
        }

        /// The longest edge, in pixels, an image drawn at size is decoded at: twice its points, for
        /// a Retina screen.
        public static func annotationPixelBound(_ size: CGSize) -> Int {
            Int(ceil(max(size.width, size.height) * 2))
        }

        /// The height of the editor of an annotation card in a body of width, read at readingSize: its
        /// image, then the line of its tools and of the note of the mark selected.
        public static func annotationEditorHeight(pixelSize: CGSize, width: CGFloat, readingSize: ReadingSize)
            -> CGFloat
        {
            annotationImageSize(pixelSize: pixelSize, width: width).height + Spacing.s
                + annotationControlHeight(readingSize: readingSize)
        }

        /// The height of the line of the tools of the editor: a control, or the note typed at the
        /// reading size with its padding when that is taller.
        static func annotationControlHeight(readingSize: ReadingSize) -> CGFloat {
            let font = NativeFont.reading(.text, at: readingSize)
            return max(Size.control, ceil(font.ascender - font.descender + font.leading) + Spacing.xxs * 2)
        }

        /// The size in pixels of an image as it shows, its orientation applied: an image whose bytes
        /// say to turn it a quarter, as a photo taken upright, shows with its width and its height
        /// swapped. size is the size of the stored pixels, data the bytes of the image, nil before
        /// they arrive.
        public static func annotationOrientedSize(_ size: CGSize, data: Data?) -> CGSize {
            guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let orientation = properties[kCGImagePropertyOrientation] as? UInt32,
                (5...8).contains(orientation)
            else { return size }
            return CGSize(width: size.height, height: size.width)
        }

        /// The body of an annotation card: its image as wide as the body, its marks drawn on it in
        /// red, each numbered in the order drawn but for words, which show themselves; then the note
        /// of each mark that has one, after its number, as the reader of an answered card reads
        /// them. A card waiting for its first mark says under its image how to start. Until the
        /// image arrives, a grey box keeps its room. VoiceOver reads how many marks it holds, then
        /// each, its number, its tool and its note.
        public static func annotationBody(_ content: AnnotationCardContent, width: CGFloat, locale: Locale)
            -> RowLayout
        {
            let size = annotationImageSize(pixelSize: content.pixelSize, width: width)
            let frame = CGRect(origin: .zero, size: size)
            var result = RowLayout(width: width, height: size.height)
            if let image = content.image {
                result.items.append(.image(image, frame: frame, radius: Radius.tight, fit: .fit))
            } else {
                result.items.append(.fill(frame, radius: Radius.tight, color: .fill))
            }
            let geometry = AnnotationGeometry(pixelSize: content.pixelSize, frame: frame)
            result.items += geometry.items(content.marks)
            if content.invitesMarks, content.marks.isEmpty {
                let hint = TextBlock(
                    NativeText.label(annotationInvitation(locale: locale), style: .subtitle, color: .textSecondary),
                    width: width, selectable: false)
                result.height += Spacing.xs
                result.items.append(.text(hint, origin: CGPoint(x: 0, y: result.height), clip: nil))
                result.height += hint.size.height
            }
            let notes = annotationNotes(content.marks, width: width)
            if notes.height > 0 {
                result.height += Spacing.s
                result.append(notes.offset(down: result.height))
                result.height += notes.height
            }
            result.accessibilityLabel = annotationSpokenText(content, locale: locale)
            return result
        }

        /// The button of the footer of a waiting annotation card, after the chrome's "Cancel": "Send",
        /// which sends the marks drawn, dimmed while there are none.
        public static func annotationButtons(hasMarks: Bool, locale: Locale) -> [CardFooterButton] {
            [
                CardFooterButton(
                    title: LocalizedStringResource("Send", table: "CardAnnotation", bundle: #bundle).string(in: locale),
                    command: CardCommand.answer, style: .primary, isEnabled: hasMarks)
            ]
        }

        /// What VoiceOver calls the click on the image of a waiting card, which opens its editor.
        public static func annotationActivateLabel(locale: Locale) -> String {
            LocalizedStringResource("Mark up the image", table: "CardAnnotation", bundle: #bundle).string(in: locale)
        }

        /// What the line an answered annotation card folds into says of its answer: how many marks
        /// the user drew, "3 marks".
        public static func annotationSummary(markCount: Int, locale: Locale) -> String {
            LocalizedStringResource("\(markCount) marks", table: "CardAnnotation", bundle: #bundle).string(in: locale)
        }

        /// What a card waiting for its first mark says under its image.
        static func annotationInvitation(locale: Locale) -> String {
            LocalizedStringResource("Click the image to mark it up", table: "CardAnnotation", bundle: #bundle)
                .string(in: locale)
        }

        /// The notes of the marks, one under the other, each after the number of its mark; words,
        /// which show on the image, and marks without a note are left out.
        private static func annotationNotes(_ marks: [AnnotationMark], width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let badge = AnnotationGeometry.badgeSide
            let left = badge + Spacing.s
            for (index, mark) in marks.enumerated() where mark.shape != .text {
                guard let note = mark.trimmedNote else { continue }
                if result.height > 0 { result.height += Spacing.xxs }
                let block = TextBlock(NativeText.label(note, style: .text), width: max(width - left, 1))
                // The number sits on the middle of the capitals of the first line.
                let center = result.height + block.firstBaseline - NativeFont.style(.text).capHeight / 2
                result.items += AnnotationGeometry.badge(index + 1, center: CGPoint(x: badge / 2, y: center))
                result.items.append(.text(block, origin: CGPoint(x: left, y: result.height), clip: nil))
                result.height += block.size.height
            }
            return result
        }

        /// What VoiceOver says of the body of an annotation card: how to start, for a card waiting
        /// for its first mark; otherwise how many marks it holds, then a sentence per mark, its
        /// number, its tool and its note.
        static func annotationSpokenText(_ content: AnnotationCardContent, locale: Locale) -> String {
            if content.marks.isEmpty {
                return content.invitesMarks ? annotationInvitation(locale: locale) : ""
            }
            var lines = [annotationSummary(markCount: content.marks.count, locale: locale)]
            for (index, mark) in content.marks.enumerated() {
                lines.append(
                    AccessibilityText.sentence([
                        annotationMarkName(index + 1, locale: locale), mark.shape.title(locale: locale),
                        mark.trimmedNote,
                    ]))
            }
            return lines.joined(separator: "\n")
        }

        /// The name of a mark by its number, "Mark 2", as VoiceOver says it.
        static func annotationMarkName(_ number: Int, locale: Locale) -> String {
            LocalizedStringResource("Mark \(number)", table: "CardAnnotation", bundle: #bundle).string(in: locale)
        }
    }
#endif
