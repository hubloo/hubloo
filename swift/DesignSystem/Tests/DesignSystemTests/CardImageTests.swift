import AppKit
import Testing

@testable import DesignSystem

/// The body of the image card: a lone image whole under its height, a gallery in balanced rows, the
/// clicks that open them, the tag of the header, and what VoiceOver says of it.
@Suite struct CardImageTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")

    /// A grey image of width by height pixels.
    private func decoded(_ width: Int, _ height: Int) throws -> RowImage {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return RowImage(try #require(context.makeImage()))
    }

    /// An image of the card, drawn, of width by height pixels.
    private func image(
        _ width: Int, _ height: Int, caption: String? = nil, name: String = "shot.png"
    ) throws -> ImageCardContent.Image {
        ImageCardContent.Image(
            caption: caption, name: name, pixelWidth: width, pixelHeight: height,
            picture: .ready(try decoded(width, height)))
    }

    /// The frames of the images a layout draws, in their order.
    private func frames(_ layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .image(_, let frame, _, _) = item { frame } else { nil }
        }
    }

    private func text(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    @Test func aLoneImageStandsWholeUnderItsHeightItsCaptionUnderIt() throws {
        let content = ImageCardContent(images: [try image(1760, 1080, caption: "  The settings window  ")])

        let layout = ConversationLayouts.imageBody(content, width: width, locale: english)

        let frame = try #require(frames(layout).first)
        let height = ConversationLayouts.imageLoneHeight
        #expect(frame.origin == .zero, "on the left, under the title")
        #expect(frame.height == height, "as tall as a lone image stands")
        #expect(abs(frame.width / frame.height - 1760 / 1080) < 0.01, "whole, never cropped")
        let caption = try text("The settings window", in: layout)
        #expect(caption.origin.x == 0 && caption.origin.y >= frame.maxY + Spacing.xs)
        let grey = caption.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(grey == NativeColor.textSecondary.nsColor)
        #expect(layout.height == caption.origin.y + caption.block.size.height)
        #expect(layout.hits.map(\.frame) == [frame])
        #expect(layout.hits.first?.action == .command(ConversationLayouts.imageOpenCommand(0)))
        #expect(layout.hits.first?.label == "The settings window")

        let wide = ConversationLayouts.imageBody(
            ImageCardContent(images: [try image(4000, 1000)]), width: width, locale: english)
        #expect(frames(wide).first?.width == width, "a wide image takes the width of the card")
        #expect(wide.height == frames(wide).first?.height, "no caption, nothing under it")
    }

    @Test func aSmallImageIsNeverEnlarged() throws {
        let layout = ConversationLayouts.imageBody(
            ImageCardContent(images: [try image(64, 48)]), width: width, locale: english)

        #expect(frames(layout) == [CGRect(x: 0, y: 0, width: 64, height: 48)])
    }

    @Test func aGalleryBalancesItsRowsAndOpensEachImage() throws {
        let four = ImageCardContent(images: try (0..<4).map { try image(780, 1688, caption: "Step \($0 + 1)") })

        let layout = ConversationLayouts.imageBody(four, width: width, locale: english)

        let laid = frames(layout)
        #expect(laid.count == 4)
        // Three would fit a row: four go in two rows of two rather than three and one.
        #expect(Set(laid.map(\.maxY)).count == 2)
        #expect(laid[0].maxY == laid[1].maxY && laid[2].maxY == laid[3].maxY && laid[2].minY > laid[1].maxY)
        #expect(laid.allSatisfy { $0.height <= Zoom.current.points(220) && $0.maxX <= width })
        #expect(abs(laid[0].width / laid[0].height - 780 / 1688) < 0.02, "whole in its cell")
        #expect(
            layout.hits.map(\.action) == (0..<4).map { .command(ConversationLayouts.imageOpenCommand($0)) },
            "each image opens itself")
        // The caption is centred under its image.
        let caption = try text("Step 3", in: layout)
        #expect(caption.origin.y >= laid[2].maxY && caption.origin.y < laid[2].maxY + Spacing.xs)
        let paragraph = caption.block.text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(paragraph?.alignment == .center)
        #expect(layout.height >= caption.origin.y + caption.block.size.height)
        let long = "Compact idle sessions is on, under General, at last"
        let wrapped = try text(
            long,
            in: ConversationLayouts.imageBody(
                ImageCardContent(images: try (0..<3).map { _ in try image(800, 600, caption: long) }), width: width,
                locale: english))
        #expect(wrapped.block.size.height > caption.block.size.height * 1.5, "a long caption takes a second line")

        let seven = ImageCardContent(images: try (0..<7).map { _ in try image(1600, 1000) })
        let rows = Set(frames(ConversationLayouts.imageBody(seven, width: width, locale: english)).map(\.maxY))
        #expect(rows.count == 3, "seven go in rows of three, three and one")

        let uncaptioned = ConversationLayouts.imageBody(
            ImageCardContent(images: try (0..<2).map { _ in try image(800, 600) }), width: width, locale: english)
        #expect(uncaptioned.texts.isEmpty)
        #expect(uncaptioned.height == frames(uncaptioned).map(\.maxY).max(), "no room kept for captions")
    }

    @Test func anImageOnItsWayKeepsItsRoomAndALostOneSaysSo() throws {
        let content = ImageCardContent(images: [
            try image(800, 600, caption: "Drawn"),
            ImageCardContent.Image(
                caption: "Coming", name: "b.png", pixelWidth: 800, pixelHeight: 600, picture: .loading),
            ImageCardContent.Image(name: "c.png", pixelWidth: 800, pixelHeight: 600, picture: .failed),
        ])

        let layout = ConversationLayouts.imageBody(content, width: width, locale: english)

        #expect(frames(layout).count == 1)
        let spinners = layout.items.filter { if case .spinner = $0 { true } else { false } }
        let signs = layout.items.compactMap { item -> Symbol? in
            if case .symbol(let symbol, _, _, let color, _) = item, color == .textSecondary { symbol } else { nil }
        }
        #expect(spinners.count == 1 && signs == [.alert])
        #expect(!layout.items.contains { if case .fill = $0 { true } else { false } }, "nothing nested in the card")
        #expect(layout.hits.count == 1, "only an image drawn opens")
        #expect(layout.spokenText == "Drawn\nComing\nc.png, unavailable")
        let french = ConversationLayouts.imageBody(content, width: width, locale: french)
        #expect(french.spokenText == "Drawn\nComing\nc.png, indisponible")

        let unknown = ConversationLayouts.imageBody(
            ImageCardContent(images: [ImageCardContent.Image(name: "a.heic", picture: .loading)]), width: width,
            locale: english)
        #expect(unknown.height > 0, "a lone image of unknown size keeps some room")
    }

    @Test func theHeaderTellsTheSizeOfALoneImageOrTheCountOfAGallery() throws {
        let lone = ImageCardContent(images: [try image(1179, 2556)])
        let gallery = ImageCardContent(images: try (0..<3).map { _ in try image(10, 10) })
        let unknown = ImageCardContent(images: [ImageCardContent.Image(name: "a.heic", picture: .loading)])

        #expect(ConversationLayouts.imageTag(lone, locale: english) == "1179 × 2556")
        #expect(ConversationLayouts.imageTag(lone, locale: french) == "1179 × 2556")
        #expect(ConversationLayouts.imageTag(gallery, locale: english) == "3 images")
        #expect(ConversationLayouts.imageTag(gallery, locale: french) == "3 images")
        #expect(ConversationLayouts.imageTag(unknown, locale: english) == nil, "nothing to show")
    }

    @Test func anImageIsDecodedAtTwiceTheMostTheCardDrawsOfIt() {
        let height = ConversationLayouts.imageLoneHeight

        #expect(ConversationLayouts.imagePixelSize(pixelWidth: 780, pixelHeight: 1688, count: 1) == Int(height * 2))
        #expect(
            ConversationLayouts.imagePixelSize(pixelWidth: 1600, pixelHeight: 1000, count: 1)
                == Int((height * 1.6 * 2).rounded(.up)))
        #expect(
            ConversationLayouts.imagePixelSize(pixelWidth: 0, pixelHeight: 0, count: 1)
                == Int((height * 16 / 9 * 2).rounded(.up)), "an unknown size is taken as a screenshot of a Mac")
        #expect(ConversationLayouts.imagePixelSize(pixelWidth: 40000, pixelHeight: 100, count: 1) == 4096)
        #expect(
            ConversationLayouts.imagePixelSize(pixelWidth: 1600, pixelHeight: 1000, count: 3)
                == Int(Zoom.current.points(220) * 2))
    }

    @Test func theCommandOfAClickNamesItsImage() {
        #expect(ConversationLayouts.imageIndex(opening: ConversationLayouts.imageOpenCommand(2)) == 2)
        #expect(ConversationLayouts.imageOpenCommand(0).hasPrefix("card/"), "the chat hands it to the card")
        #expect(ConversationLayouts.imageIndex(opening: "card/image/open/x") == nil)
        #expect(ConversationLayouts.imageIndex(opening: "card/image/open/-1") == nil)
        #expect(ConversationLayouts.imageIndex(opening: CardCommand.open) == nil)
    }

    @Test func theCardReadsItsImagesAfterItsHeading() throws {
        let content = ImageCardContent(images: [
            try image(780, 1688, caption: "Welcome"), try image(780, 1688, name: "email.png"),
        ])

        let card = ConversationLayouts.card(
            header: CardHeader(
                symbol: .photo, title: "Sign-up", tag: ConversationLayouts.imageTag(content, locale: english)),
            state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width, locale: english
        ) { ConversationLayouts.imageBody(content, width: $0, locale: english) }

        #expect(card.spokenText == "Sign-up, 2 images\nWelcome\nemail.png")
    }

    @MainActor
    @Test func theGalleryDrawsItsScreenshots() {
        let layout = GalleryCardImage.layout(width: width)

        #expect(frames(layout).count == 4)
        #expect(layout.texts.contains { $0.block.text.string == "· 1760 × 1080" })
    }
}
