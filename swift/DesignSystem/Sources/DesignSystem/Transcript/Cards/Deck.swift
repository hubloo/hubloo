#if os(macOS)
    import AppKit

    /// DeckSlideLayout is how a slide of a deck lays out its text, its figures and its image.
    public enum DeckSlideLayout: Sendable, Hashable, CaseIterable {
        /// A title slide: its headings and its text centred.
        case title
        /// Its text from the top.
        case content
        /// Its text on the left, its aside or its image on the right.
        case twoColumns
        /// Its text on top, its figures large under it, side by side.
        case figures
        /// Its text on top, its image under it.
        case image
    }

    /// DeckCommand names the commands of the deck card, which its element runs: the buttons of its
    /// header, and the slide the window presenting the deck steps to.
    public enum DeckCommand {
        /// Shows the slide before the one shown.
        public static let previous = "card/deck/previous"
        /// Shows the slide after the one shown.
        public static let next = "card/deck/next"
        /// Presents the deck full screen, in a window of its own.
        public static let present = "card/deck/present"
        /// What the commands that show a slide given by its index start with.
        public static let showPrefix = "card/deck/show/"

        /// Shows the slide at index, as the window presenting the deck steps to it.
        public static func show(_ index: Int) -> String { "\(showPrefix)\(index)" }

        /// The index of the slide a command of `show(_:)` names; nil for another command.
        public static func shown(by command: String) -> Int? {
            guard command.hasPrefix(showPrefix) else { return nil }
            return Int(command.dropFirst(showPrefix.count))
        }
    }

    /// DeckCardContent is what a deck card shows: slides, one at a time, the one the reader is on.
    public struct DeckCardContent: Sendable, Hashable {
        /// Figure is a key figure of a slide: a number drawn large, and what it counts.
        public struct Figure: Sendable, Hashable {
            /// The figure as it reads ("−62 %").
            public var value: String
            /// What it counts, in a few words.
            public var label: String

            public init(value: String, label: String) {
                self.value = value
                self.label = label
            }
        }

        /// Picture is the image of a slide: its pixels once they arrived, and the shape it keeps
        /// until then, so the slide does not move as they come.
        public struct Picture: Sendable, Hashable {
            /// What names the image, whatever the size its pixels are decoded at.
            public var id: String
            /// The name of its file, which VoiceOver says.
            public var name: String
            /// Its pixels; nil while they come, or when they could not be fetched.
            public var image: RowImage?
            /// Its width over its height, as measured before its pixels came; nil when unknown.
            public var aspect: CGFloat?
            /// Whether its pixels could not be fetched: it draws missing rather than to come.
            public var isMissing: Bool

            public init(
                id: String, name: String = "", image: RowImage? = nil, aspect: CGFloat? = nil, isMissing: Bool = false
            ) {
                self.id = id
                self.name = name
                self.image = image
                self.aspect = aspect
                self.isMissing = isMissing
            }

            public static func == (lhs: Picture, rhs: Picture) -> Bool {
                lhs.id == rhs.id && lhs.name == rhs.name && lhs.image === rhs.image && lhs.aspect == rhs.aspect
                    && lhs.isMissing == rhs.isMissing
            }

            public func hash(into hasher: inout Hasher) {
                hasher.combine(id)
                hasher.combine(image != nil)
                hasher.combine(isMissing)
            }
        }

        /// Slide is one slide of a deck.
        public struct Slide: Sendable, Hashable {
            /// How it lays out its content.
            public var layout: DeckSlideLayout
            /// Its text, in Markdown; empty for a slide of figures or of an image alone.
            public var markdown: String
            /// The right column of a slide in two columns, in Markdown; nil for none.
            public var aside: String?
            /// The figures of a slide of figures.
            public var figures: [Figure]
            /// Its image: the image of a slide of an image, or the right column of a slide in two
            /// columns; nil for none.
            public var picture: Picture?
            /// What the presenter says over it, which only the window that presents the deck shows;
            /// nil for nothing.
            public var notes: String?

            public init(
                layout: DeckSlideLayout = .content, markdown: String, aside: String? = nil, figures: [Figure] = [],
                picture: Picture? = nil, notes: String? = nil
            ) {
                self.layout = layout
                self.markdown = markdown
                self.aside = aside
                self.figures = figures
                self.picture = picture
                self.notes = notes
            }
        }

        /// The slides, in their order.
        public var slides: [Slide]
        /// The index of the slide shown, kept within the slides.
        public var shown: Int

        public init(slides: [Slide], shown: Int = 0) {
            self.slides = slides
            self.shown = min(max(shown, 0), max(slides.count - 1, 0))
        }

        /// The slide shown; nil for a deck without slides.
        public var shownSlide: Slide? {
            slides.indices.contains(shown) ? slides[shown] : nil
        }

        /// Whether a slide of the deck has notes, which the window that presents it then offers.
        public var hasNotes: Bool {
            slides.contains { $0.notes != nil }
        }
    }

    extension ConversationLayouts {
        /// The width of a slide in the window that presents it: the window scales the slide drawn
        /// there, so its text keeps to the slide the proportions it has in the conversation.
        public static var deckCanvasWidth: CGFloat { Zoom.current.points(640) }

        /// The width of a slide over its height.
        static let deckAspect: CGFloat = 16 / 9

        /// The tag of the header of a deck card: which slide shows, "2 of 5"; nil for a deck of one
        /// slide, which has nothing to count.
        public static func deckTag(_ content: DeckCardContent, locale: Locale) -> String? {
            guard content.slides.count > 1 else { return nil }
            return LocalizedStringResource(
                "\(content.shown + 1) of \(content.slides.count)", table: "CardDeck", bundle: #bundle
            ).string(in: locale)
        }

        /// The buttons of the header of a deck card: the slide before and the slide after, for a deck
        /// of more than one, then the one that presents it full screen. The arrows stop at the ends
        /// of the deck: the slide before is disabled on the first slide, the slide after on the last.
        public static func deckButtons(_ content: DeckCardContent, locale: Locale) -> [CardHeaderButton] {
            let present = CardHeaderButton(
                symbol: .present, command: DeckCommand.present, label: DeckWords.present.string(in: locale))
            guard content.slides.count > 1 else { return [present] }
            return [
                CardHeaderButton(
                    symbol: .chevronLeft, command: DeckCommand.previous, label: DeckWords.previous.string(in: locale),
                    isEnabled: content.shown > 0),
                CardHeaderButton(
                    symbol: .chevronRight, command: DeckCommand.next, label: DeckWords.next.string(in: locale),
                    isEnabled: content.shown < content.slides.count - 1),
                present,
            ]
        }

        /// The body of a deck card: the slide shown, drawn with the text of the messages, its
        /// headings and lists, its links written and opened as theirs. A title slide centres its
        /// text; two columns put the aside or the image on the right of the text; figures stand
        /// large side by side under the text; an image fills the width under it, no taller than a
        /// slide. An image that has not come keeps its room, faint, and one that could not be
        /// fetched shows the symbol of a photo there. Its texts are read at readingSize, as the
        /// messages around it. VoiceOver reads the texts of the slide and names its image.
        public static func deckBody(
            _ content: DeckCardContent, width: CGFloat, locale: Locale, readingSize: ReadingSize = .medium
        ) -> RowLayout {
            guard let slide = content.shownSlide else { return .empty(width: width) }
            var laid = DeckSlideDrawing(
                slide: slide, index: content.shown, width: width, height: width / deckAspect, readingSize: readingSize
            ).layout()
            if slide.layout == .title {
                laid = laid.offset(down: Spacing.s)
                laid.height += Spacing.s * 2
            }
            laid.accessibilityLabel = deckSpokenText(slide, laid: laid, locale: locale)
            return laid
        }

        /// A slide as the window that presents the deck draws it: at `deckCanvasWidth`, as high as a
        /// slide or as its content when taller, its content within a margin, a title slide in the
        /// middle of it. Its texts take the medium reading size, which the window scales.
        public static func deckCanvas(_ slide: DeckCardContent.Slide, index: Int, locale: Locale) -> RowLayout {
            let width = deckCanvasWidth
            let margin = Spacing.xl
            let slideHeight = width / deckAspect
            let inner = DeckSlideDrawing(
                slide: slide, index: index, width: width - margin * 2, height: slideHeight - margin * 2,
                readingSize: .medium
            ).layout()
            let height = max(slideHeight, inner.height + margin * 2)
            let top = slide.layout == .title ? (height - inner.height) / 2 : margin
            var result = RowLayout(width: width, height: height)
            result.append(inner.offset(right: margin, down: top))
            result.accessibilityLabel = deckSpokenText(slide, laid: inner, locale: locale)
            return result
        }

        /// What VoiceOver says of a slide: its texts, one a line, then the name of its image.
        static func deckSpokenText(_ slide: DeckCardContent.Slide, laid: RowLayout, locale: Locale) -> String {
            // The markers of the lists and the labels of the blocks of code are no text of the slide.
            var lines = laid.texts.filter(\.block.isSelectable).map(\.block.text.string)
            if let picture = slide.picture {
                let named =
                    picture.name.isEmpty
                    ? LocalizedStringResource("Image", table: "CardDeck", bundle: #bundle)
                    : LocalizedStringResource("Image \(picture.name)", table: "CardDeck", bundle: #bundle)
                lines.append(named.string(in: locale))
            }
            return lines.joined(separator: "\n")
        }
    }

    /// DeckWords are the words of the deck card and of its presenter, in the language of the reader.
    enum DeckWords {
        static let previous = LocalizedStringResource("Previous slide", table: "CardDeck", bundle: #bundle)
        static let next = LocalizedStringResource("Next slide", table: "CardDeck", bundle: #bundle)
        static let present = LocalizedStringResource("Present", table: "CardDeck", bundle: #bundle)
        static let showNotes = LocalizedStringResource("Show the notes", table: "CardDeck", bundle: #bundle)
        static let hideNotes = LocalizedStringResource("Hide the notes", table: "CardDeck", bundle: #bundle)
        static let close = LocalizedStringResource("Close", table: "CardDeck", bundle: #bundle)
    }
#endif
