import AppKit
import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The deck card: its slides mapped onto the design system, the slide the reader is on, and the
/// buttons of its header that step through them.
extension CardRowsTests {
    /// A slide of a deck.
    static func slide(
        _ layout: Hubloo_V1_DeckLayout = .content, _ markdown: String, aside: String = "",
        figures: [(String, String)] = [], image: String = "", notes: String = ""
    ) -> Hubloo_V1_DeckSlide {
        .with { slide in
            slide.layout = layout
            slide.markdown = markdown
            slide.aside = aside
            slide.figures = figures.map { figure in
                .with {
                    $0.value = figure.0
                    $0.label = figure.1
                }
            }
            slide.imageAssetID = image
            slide.notes = notes
        }
    }

    /// A card of `present` showing slides, with the asset of an image of 1280 by 640 pixels.
    static func deck(_ slides: [Hubloo_V1_DeckSlide]) -> Hubloo_V1_Card {
        .with {
            $0.cardID = "crd_9"
            $0.toolName = "present"
            $0.title = "Compact idle sessions"
            $0.fallbackText = "1. Compact idle sessions"
            $0.symbol = "play.rectangle"
            $0.state = .shown
            $0.assets = [
                .with {
                    $0.assetID = "ast_1"
                    $0.mediaType = "image/png"
                    $0.width = 1280
                    $0.height = 640
                    $0.name = "marker.png"
                }
            ]
            $0.deck = .with { $0.slides = slides }
        }
    }

    /// The bytes of a PNG of width by height pixels.
    static func png(width: Int, height: Int) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    @Test func aDeckMapsItsSlidesOntoTheDesignSystem() throws {
        let card = Self.deck([
            Self.slide(.title, "# Compact idle sessions", notes: "Five minutes."),
            Self.slide(.twoColumns, "The problem", aside: "The fix"),
            Self.slide(.figures, "", figures: [("−62 %", "response time")]),
            Self.slide(.image, "## The marker", image: "ast_1"),
            Self.slide(.unspecified, "Next"),
            Self.slide(.UNRECOGNIZED(9), "From a newer service"),
        ])

        let content = try #require(
            CardRows.deckContent(card, state: CardRowState(), assets: CardAssets(), pixels: 1000))

        #expect(content.slides.map(\.layout) == [.title, .twoColumns, .figures, .image, .content, .content])
        #expect(content.slides.map(\.notes) == ["Five minutes.", nil, nil, nil, nil, nil], "empty notes are none")
        #expect(content.slides.map(\.aside) == [nil, "The fix", nil, nil, nil, nil])
        #expect(content.slides[2].figures == [DeckCardContent.Figure(value: "−62 %", label: "response time")])
        let picture = try #require(content.slides[3].picture)
        #expect(picture.id == "ast_1" && picture.name == "marker.png" && picture.aspect == 2)
        #expect(picture.image == nil && !picture.isMissing, "an image not fetched yet is to come")
        #expect(content.slides.filter { $0.picture != nil }.count == 1)
        #expect(content.shown == 0)
        #expect(CardRows.deckContent(Self.deck([]), state: CardRowState(), assets: CardAssets(), pixels: 1) == nil)
    }

    /// The picture of the one slide of card, laid out away from the main thread, as the conversation
    /// lays its rows out.
    static func picture(_ card: Hubloo_V1_Card, assets: CardAssets) async -> DeckCardContent.Picture? {
        await Task.detached {
            CardRows.deckContent(card, state: CardRowState(), assets: assets, pixels: 100)?.slides[0].picture
        }.value
    }

    @Test func theImageOfASlideIsDrawnOnceDecodedAndMissingOnceFailed() async throws {
        let card = Self.deck([Self.slide(.image, "", image: "ast_1")])
        let ready = CardAssets(ready: ["ast_1": try Self.png(width: 40, height: 20)], sessionID: "ses_deck_ready")
        let garbled = CardAssets(ready: ["ast_1": Data("no image".utf8)], sessionID: "ses_deck_garbled")

        let drawn = try #require(await Self.picture(card, assets: ready))
        let failed = try #require(await Self.picture(card, assets: CardAssets(failed: ["ast_1"])))
        let undecoded = try #require(await Self.picture(card, assets: garbled))
        let fetched = CardAssets(ready: ["ast_1": try Self.png(width: 40, height: 20)], sessionID: "ses_deck_main")
        let onMain = try #require(
            CardRows.deckContent(card, state: CardRowState(), assets: fetched, pixels: 100)?.slides[0].picture)

        #expect(drawn.image?.aspect == 2 && !drawn.isMissing)
        #expect(failed.image == nil && failed.isMissing)
        #expect(
            undecoded.image == nil && !undecoded.isMissing,
            "the first layout of bytes that are no image keeps the room of one, until the chat says they failed")
        #expect(onMain.image == nil && !onMain.isMissing, "the main thread draws its room until it is decoded")
    }

    /// A deck of count slides, each showing an image of its own, "ast_<index>", and the assets of
    /// those images, ready, in the session sessionID.
    static func deckOfImages(_ count: Int, sessionID: String) throws -> (Hubloo_V1_Card, CardAssets) {
        var card = Self.deck((0..<count).map { Self.slide(.image, "Slide \($0)", image: "ast_\($0)") })
        card.assets = (0..<count).map { index in
            .with {
                $0.assetID = "ast_\(index)"
                $0.mediaType = "image/png"
                $0.width = 600
                $0.height = 300
            }
        }
        let png = try Self.png(width: 600, height: 300)
        let ready = Dictionary(uniqueKeysWithValues: (0..<count).map { ("ast_\($0)", png) })
        return (card, CardAssets(ready: ready, sessionID: sessionID))
    }

    @Test func theCardDecodesTheImagesOfTheSlideShownAndOfItsNeighboursAlone() async throws {
        let (card, assets) = try Self.deckOfImages(5, sessionID: "ses_deck_window")
        let state = CardRowState(element: [CardRows.deckSlideKey: "2"])

        let content = try #require(
            await Task.detached { CardRows.deckContent(card, state: state, assets: assets, pixels: 100) }.value)
        let bare = try #require(
            await Task.detached { CardRows.deckContent(card, state: state, assets: assets, pixels: nil) }.value)

        #expect(content.slides.map { $0.picture?.image != nil } == [false, true, true, true, false])
        #expect(content.slides.allSatisfy { $0.picture?.aspect == 2 }, "every image keeps its shape")
        #expect(bare.slides.allSatisfy { $0.picture?.image == nil }, "no pixels decode none")
    }

    @Test func thePresentedDeckDecodesItsImagesAtTheSizeAskedAsItSteps() async throws {
        let (card, assets) = try Self.deckOfImages(4, sessionID: "ses_deck_presented")

        let images = try #require(CardRows.deckPresentation(card, from: 1, assets: assets, pixels: 200))
        #expect(images.content.shown == 1 && images.pixels == 200)
        #expect(images.content.slides.allSatisfy { $0.picture?.image == nil }, "the window decodes them itself")
        images.show(1)
        await images.decoded()

        #expect((0..<4).map { images.slide($0)?.picture?.image != nil } == [true, true, true, false])
        let decoded = try #require(images.slide(1)?.picture?.image)
        #expect(decoded.image.width == RowImages.bucket(200), "at the size asked, as the images of cards share it")
        images.show(3)
        await images.decoded()
        let held = (0..<4).map { images.slide($0)?.picture?.image != nil }
        #expect(held == [false, false, true, true], "the slides left behind are let go")
        #expect(CardRows.deckPresentation(Self.deck([]), from: 0, assets: assets, pixels: 200) == nil)
    }

    @Test func aDeckCardDrawsTheSlideTheReaderIsOn() throws {
        let card = Self.deck([Self.slide(.content, "## First"), Self.slide(.content, "## Second")])

        let first = cardLayout(card)
        let second = cardLayout(card, state: CardRowState(element: [CardRows.deckSlideKey: "1"]))

        #expect(texts(first).contains("First") && !texts(first).contains("Second"))
        #expect(texts(second).contains("Second"))
        #expect(texts(second).contains { $0.contains("2 of 2") }, "the header counts the slide shown")
        #expect(!texts(first).contains("1. Compact idle sessions"), "the slides, not the fallback")
        #expect(hit(DeckCommand.previous, in: first) == nil, "no slide before the first to step to")
        #expect(hit(DeckCommand.next, in: first) != nil && hit(DeckCommand.previous, in: second) != nil)
        #expect(hit(DeckCommand.next, in: second) == nil, "no slide after the last")
        #expect(hit(DeckCommand.present, in: first)?.label == "Present")

        let empty = cardLayout(Self.deck([]))
        #expect(texts(empty).contains("1. Compact idle sessions"), "a deck without slides draws its fallback")
    }

    @Test func theButtonsStepThroughTheSlidesAndStopAtEitherEnd() async {
        let entry = Self.entry(Self.deck([Self.slide(.content, "A"), Self.slide(.content, "B")]))
        var state = CardRowState()

        let back = await CardRows.perform(DeckCommand.previous, entry: entry, state: &state, context: CardContext())
        #expect(!back && CardRows.deckSlide(state) == 0, "the first slide has none before it")
        let forward = await CardRows.perform(DeckCommand.next, entry: entry, state: &state, context: CardContext())
        #expect(forward && CardRows.deckSlide(state) == 1)
        let past = await CardRows.perform(DeckCommand.next, entry: entry, state: &state, context: CardContext())
        #expect(!past && CardRows.deckSlide(state) == 1, "the last slide has none after it")
        let other = await CardRows.perform(
            "card/deck/0/code-copy/0", entry: entry, state: &state, context: CardContext())
        #expect(!other, "the deck takes no command of its blocks of code")
        let key = await CardRows.perform(CardKey.digit(1), entry: entry, state: &state, context: CardContext())
        #expect(!key && CardRows.deckSlide(state) == 1, "the deck takes no key")

        var shrunk = CardRowState(element: [CardRows.deckSlideKey: "7"])
        let fromPast = await CardRows.perform(
            DeckCommand.previous, entry: entry, state: &shrunk, context: CardContext())
        #expect(fromPast && CardRows.deckSlide(shrunk) == 0, "a slide past the deck steps back from its last")
    }

    @Test func theCardShowsTheSlideTheWindowPresentingItStepsTo() async {
        let entry = Self.entry(Self.deck((0..<4).map { Self.slide(.content, "Slide \($0)") }))
        var state = CardRowState()

        let shown = await CardRows.perform(DeckCommand.show(2), entry: entry, state: &state, context: CardContext())
        #expect(shown && CardRows.deckSlide(state) == 2)
        let again = await CardRows.perform(DeckCommand.show(2), entry: entry, state: &state, context: CardContext())
        #expect(!again, "the slide shown already")
        let past = await CardRows.perform(DeckCommand.show(40), entry: entry, state: &state, context: CardContext())
        #expect(past && CardRows.deckSlide(state) == 3, "a slide past the deck shows its last")
        let garbled = await CardRows.perform(
            DeckCommand.showPrefix + "x", entry: entry, state: &state, context: CardContext())
        #expect(!garbled && CardRows.deckSlide(state) == 3)
    }

    @Test func theSlideTheReaderIsOnIsStateOfTheChat() async {
        let (model, _) = model()
        let entry = Self.entry(Self.deck([Self.slide(.content, "A"), Self.slide(.content, "B")]))

        await model.perform(card: DeckCommand.next, on: entry)

        #expect(CardRows.deckSlide(model.cardState(entry.id)) == 1)
        #expect(commands.cards.isEmpty, "stepping sends the agent nothing")
    }
}
