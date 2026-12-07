import AppKit
import Testing

@testable import DesignSystem

/// The body of the deck card: the slide shown in each of its layouts, the header that steps through
/// the slides and presents them, the slide of the window that presents it, and what VoiceOver says.
@Suite struct CardDeckTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")

    private func text(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    /// The frames of the images a layout draws.
    private func images(_ layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .image(_, let frame, _, _) = item { frame } else { nil }
        }
    }

    /// The fills a layout draws.
    private func fills(_ layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .fill(let frame, _, _) = item { frame } else { nil }
        }
    }

    /// The symbols a layout draws.
    private func symbols(_ layout: RowLayout) -> [Symbol] {
        layout.items.compactMap { item in
            if case .symbol(let symbol, _, _, _, _) = item { symbol } else { nil }
        }
    }

    /// A deck of the one slide given.
    private func body(_ slide: DeckCardContent.Slide, width: CGFloat? = nil) -> RowLayout {
        ConversationLayouts.deckBody(
            DeckCardContent(slides: [slide]), width: width ?? self.width, locale: english)
    }

    /// An image of width by height pixels.
    private func image(width: Int, height: Int) throws -> RowImage {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return RowImage(try #require(context.makeImage()))
    }

    @Test func aDeckShowsOneSlideAtATime() throws {
        let content = DeckCardContent(
            slides: [
                DeckCardContent.Slide(markdown: "## First"), DeckCardContent.Slide(markdown: "## Second"),
                DeckCardContent.Slide(markdown: "## Third"),
            ], shown: 1)

        let layout = ConversationLayouts.deckBody(content, width: width, locale: english)

        #expect(layout.texts.map(\.block.text.string) == ["Second"])
        #expect(DeckCardContent(slides: content.slides, shown: 9).shown == 2, "the slide shown stays in the deck")
        #expect(DeckCardContent(slides: content.slides, shown: -1).shown == 0)
        #expect(ConversationLayouts.deckBody(DeckCardContent(slides: []), width: width, locale: english).height == 0)
    }

    @Test func aContentSlideIsWrittenAsAMessage() throws {
        let layout = body(DeckCardContent.Slide(markdown: "## Next\n- Measure it\n- Ship it"))

        let heading = try text("Next", in: layout)
        let item = try text("Measure it", in: layout)
        #expect(heading.origin.x == 0 && item.origin.y > heading.origin.y)
        #expect(item.origin.x > 0, "the items of a list stand after their marker")
        let font = try #require(heading.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.pointSize == ReadingRole.heading(2).size(at: .medium), "the headings of a message")
        #expect(layout.texts.contains { $0.block.text.string == "•" })

        let large = ConversationLayouts.deckBody(
            DeckCardContent(slides: [DeckCardContent.Slide(markdown: "## Next")]), width: width, locale: english,
            readingSize: .large)
        let largeFont = try #require(
            try text("Next", in: large).block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(largeFont.pointSize == ReadingRole.heading(2).size(at: .large), "at the reading size of the chat")
    }

    @Test func aTitleSlideCentresItsTextTheParagraphsGrey() throws {
        let layout = body(DeckCardContent.Slide(layout: .title, markdown: "# Compact idle sessions\nFor Monday"))

        let title = try text("Compact idle sessions", in: layout)
        let subtitle = try text("For Monday", in: layout)
        for line in [title, subtitle] {
            let style = line.block.text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            #expect(style?.alignment == .center)
        }
        let grey = subtitle.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(grey == NativeColor.textSecondary.nsColor)
        #expect(title.origin.y > 0, "a title slide keeps a little room above its title")
        #expect(layout.height > subtitle.origin.y + subtitle.block.size.height, "and below its text")
    }

    @Test func twoColumnsSetTheAsideOnTheRightOfTheText() throws {
        let layout = body(
            DeckCardContent.Slide(layout: .twoColumns, markdown: "The problem", aside: "The fix"))

        let left = try text("The problem", in: layout)
        let right = try text("The fix", in: layout)
        #expect(left.origin.x == 0)
        #expect(right.origin.x > width / 2 && right.origin.y == left.origin.y, "side by side, from their top")
        #expect(right.origin.x + right.block.size.width <= width)
    }

    @Test func twoColumnsSetTheImageOnTheRight() throws {
        let picture = DeckCardContent.Picture(id: "ast_1", image: try image(width: 400, height: 300))
        let layout = body(DeckCardContent.Slide(layout: .twoColumns, markdown: "The marker", picture: picture))

        let frame = try #require(images(layout).first)
        #expect(frame.minX > width / 2 && frame.minY == 0)
        #expect(abs(frame.width / frame.height - 4 / 3) < 0.02, "the image keeps its shape")
    }

    @Test func figuresStandLargeSideBySideUnderTheText() throws {
        let layout = body(
            DeckCardContent.Slide(
                layout: .figures, markdown: "## After a pause",
                figures: [
                    DeckCardContent.Figure(value: "−62 %", label: "response time"),
                    DeckCardContent.Figure(value: "−48 %", label: "tokens read again"),
                ]))

        let heading = try text("After a pause", in: layout)
        let first = try text("−62 %", in: layout)
        let second = try text("−48 %", in: layout)
        let label = try text("response time", in: layout)
        #expect(first.origin.y > heading.origin.y + heading.block.size.height)
        #expect(first.origin.y == second.origin.y && second.origin.x > first.origin.x + first.block.size.width)
        #expect(label.origin.x == first.origin.x && label.origin.y > first.origin.y)
        let font = try #require(first.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.pointSize == ReadingRole.heading(1).size(at: .medium), "a figure is drawn large")
        let grey = label.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(grey == NativeColor.textSecondary.nsColor)
    }

    @Test func anImageFillsTheWidthNoTallerThanASlide() throws {
        let wide = DeckCardContent.Picture(id: "ast_1", image: try image(width: 900, height: 300))
        let tall = DeckCardContent.Picture(id: "ast_2", image: try image(width: 300, height: 900))

        let laidWide = body(DeckCardContent.Slide(layout: .image, markdown: "## The marker", picture: wide))
        let laidTall = body(DeckCardContent.Slide(layout: .image, markdown: "", picture: tall))

        let wideFrame = try #require(images(laidWide).first)
        let heading = try text("The marker", in: laidWide)
        #expect(wideFrame.width == width && wideFrame.height == (width / 3).rounded())
        #expect(wideFrame.minY > heading.origin.y + heading.block.size.height, "the image stands under the text")
        let tallFrame = try #require(images(laidTall).first)
        #expect(tallFrame.minY == 0, "an image alone starts the slide")
        #expect(tallFrame.height <= (width * 9 / 16).rounded(.up) && tallFrame.width < width)
    }

    @Test func anImageToComeKeepsItsRoomAndOneMissingSaysSo() throws {
        let coming = DeckCardContent.Picture(id: "ast_1", aspect: 2)
        let missing = DeckCardContent.Picture(id: "ast_1", aspect: 2, isMissing: true)

        let laidComing = body(DeckCardContent.Slide(layout: .image, markdown: "", picture: coming))
        let laidMissing = body(DeckCardContent.Slide(layout: .image, markdown: "", picture: missing))

        #expect(images(laidComing).isEmpty)
        #expect(fills(laidComing) == [CGRect(x: 0, y: 0, width: width, height: width / 2)], "its room, faint")
        #expect(symbols(laidComing).isEmpty, "an image to come shows nothing more")
        #expect(symbols(laidMissing) == [.photo], "a missing image shows the symbol of a photo")
        #expect(laidComing.height == laidMissing.height)
    }

    @Test func theHeaderCountsTheSlidesAndStepsThroughThem() throws {
        let slides = (1...5).map { DeckCardContent.Slide(markdown: "Slide \($0)") }
        let deck = DeckCardContent(slides: slides, shown: 1)

        #expect(ConversationLayouts.deckTag(deck, locale: english) == "2 of 5")
        #expect(ConversationLayouts.deckTag(deck, locale: french) == "2 sur 5")
        let buttons = ConversationLayouts.deckButtons(deck, locale: english)
        #expect(buttons.map(\.command) == [DeckCommand.previous, DeckCommand.next, DeckCommand.present])
        #expect(buttons.map(\.label) == ["Previous slide", "Next slide", "Present"])
        #expect(buttons.map(\.symbol) == [.chevronLeft, .chevronRight, .present])
        #expect(buttons.map(\.isEnabled) == [true, true, true])
        let first = DeckCardContent(slides: slides, shown: 0)
        let last = DeckCardContent(slides: slides, shown: 4)
        #expect(
            ConversationLayouts.deckButtons(first, locale: english).map(\.isEnabled) == [false, true, true],
            "no slide before the first")
        #expect(
            ConversationLayouts.deckButtons(last, locale: english).map(\.isEnabled) == [true, false, true],
            "no slide after the last")
        #expect(
            ConversationLayouts.deckButtons(deck, locale: french).map(\.label) == [
                "Diapositive précédente", "Diapositive suivante", "Présenter",
            ])
        #expect(DeckCommand.previous.hasPrefix("card/") && DeckCommand.present.hasPrefix("card/"))
        #expect(DeckCommand.show(3).hasPrefix("card/") && DeckCommand.shown(by: DeckCommand.show(3)) == 3)
        #expect(DeckCommand.shown(by: DeckCommand.next) == nil)

        let single = DeckCardContent(slides: [slides[0]])
        #expect(ConversationLayouts.deckTag(single, locale: english) == nil, "one slide has nothing to count")
        #expect(ConversationLayouts.deckButtons(single, locale: english).map(\.command) == [DeckCommand.present])
    }

    @Test func theButtonsOfTheHeaderAreHitsOfTheCard() throws {
        let deck = DeckCardContent(slides: [DeckCardContent.Slide(markdown: "A"), DeckCardContent.Slide(markdown: "B")])

        let card = ConversationLayouts.card(
            header: CardHeader(
                symbol: .deck, title: "Review", tag: ConversationLayouts.deckTag(deck, locale: english),
                trailing: ConversationLayouts.deckButtons(deck, locale: english)),
            state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width, locale: english
        ) { ConversationLayouts.deckBody(deck, width: $0, locale: english) }

        let commands = card.hits.compactMap { hit in
            if case .command(let command) = hit.action { command } else { nil }
        }
        #expect(commands == [DeckCommand.next, DeckCommand.present], "no slide before the first to step to")
        #expect(card.spokenText.hasPrefix("Review, 1 of 2\nA"))
    }

    @Test func voiceOverReadsTheSlideAndNamesItsImage() throws {
        let slide = DeckCardContent.Slide(
            layout: .image, markdown: "## The marker\n- In place",
            picture: DeckCardContent.Picture(id: "a", name: "marker.png"),
            notes: "Not on the slide.")

        let inEnglish = body(slide).spokenText
        let inFrench = ConversationLayouts.deckBody(DeckCardContent(slides: [slide]), width: width, locale: french)
            .spokenText

        #expect(inEnglish == "The marker\nIn place\nImage marker.png", "no marker of a list, no notes")
        #expect(inFrench.hasSuffix("\nImage marker.png"))
        let unnamed = DeckCardContent.Slide(layout: .image, markdown: "", picture: DeckCardContent.Picture(id: "a"))
        #expect(body(unnamed).spokenText == "Image")
    }

    @Test func aLinkOfASlideOpensOnlyAsALinkOfAMessage() throws {
        let layout = body(
            DeckCardContent.Slide(markdown: "See [the issue](https://example.com/431) and [this](javascript:alert(1))"))

        let line = try #require(layout.texts.first { $0.block.text.string.hasPrefix("See") })
        let string = line.block.text.string as NSString
        let issue = line.block.text.attribute(.link, at: string.range(of: "the issue").location, effectiveRange: nil)
        let script = line.block.text.attribute(.link, at: string.range(of: "this").location, effectiveRange: nil)
        #expect(issue != nil)
        #expect(script == nil, "a script is drawn as plain text")
    }

    @Test func thePresentedSlideIsASlideOfItsOwnWidth() throws {
        let content = DeckCardContent.Slide(markdown: "## Next\n- Measure it")
        let title = DeckCardContent.Slide(layout: .title, markdown: "# Compact idle sessions")
        let long = DeckCardContent.Slide(markdown: (1...40).map { "- Point \($0)" }.joined(separator: "\n"))
        let canvasWidth = ConversationLayouts.deckCanvasWidth

        let laidContent = ConversationLayouts.deckCanvas(content, index: 0, locale: english)
        let laidTitle = ConversationLayouts.deckCanvas(title, index: 0, locale: english)
        let laidLong = ConversationLayouts.deckCanvas(long, index: 0, locale: english)

        #expect(laidContent.width == canvasWidth && laidContent.height == canvasWidth * 9 / 16)
        let heading = try text("Next", in: laidContent)
        #expect(heading.origin.x == Spacing.xl, "the content stands within a margin")
        let centred = try text("Compact idle sessions", in: laidTitle)
        let middle = centred.origin.y + centred.block.size.height / 2
        #expect(abs(middle - laidTitle.height / 2) < Spacing.l, "a title slide stands in the middle")
        #expect(laidLong.height > canvasWidth * 9 / 16, "a long slide grows rather than cut its text")
        #expect(laidContent.spokenText == "Next\nMeasure it")
    }
}
