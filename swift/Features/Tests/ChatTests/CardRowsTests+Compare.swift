import AppKit
import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The compare card: its two images mapped onto the design system from the assets of the card, as
/// they arrive, and shown in Quick Look on a click.
extension CardRowsTests {
    /// The bytes of an image of width by height pixels.
    static func comparePNG(width: Int, height: Int) throws -> Data {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    /// A card of `compare_images` comparing the assets before and after, listed at width by height
    /// pixels.
    static func compare(
        before: String, after: String, width: Int32 = 760, height: Int32 = 560, labels: (String, String) = ("", ""),
        caption: String = ""
    ) -> Hubloo_V1_Card {
        .with { card in
            card.cardID = "crd_4"
            card.toolName = "compare_images"
            card.title = "Sign-in button aligned"
            card.fallbackText = "Before: shots/login-main.png\nAfter: shots/login-fix.png"
            card.symbol = "square.split.2x1"
            card.state = .shown
            card.assets = [before, after].map { id in
                .with {
                    $0.assetID = id
                    $0.mediaType = "image/png"
                    $0.width = width
                    $0.height = height
                    $0.name = "\(id).png"
                }
            }
            card.compare = .with {
                $0.before = .with {
                    $0.assetID = before
                    $0.label = labels.0
                }
                $0.after = .with {
                    $0.assetID = after
                    $0.label = labels.1
                }
                $0.caption = caption
            }
        }
    }

    /// The content of card, laid out off the main thread, where the images of its assets decode.
    static func compareContent(_ card: Hubloo_V1_Card, assets: CardAssets) async -> CompareCardContent? {
        await Task.detached { CardRows.compareContent(card, assets: assets, width: 500) }.value
    }

    @Test func aComparisonMapsItsImagesAsTheyArrive() async throws {
        let card = Self.compare(
            before: "ast_cmp_map_1", after: "ast_cmp_map_2", labels: ("main", ""), caption: "The button lines up.")
        let assets = CardAssets(ready: ["ast_cmp_map_1": try Self.comparePNG(width: 76, height: 56)])

        let content = try #require(await Self.compareContent(card, assets: assets))

        #expect(content.before.label == "main" && content.after.label == nil, "an empty label is none")
        #expect(content.caption == "The button lines up.")
        #expect(abs((content.aspect ?? 0) - 760.0 / 560.0) < 0.0001, "the size the service read")
        #expect(content.before.image != nil && !content.before.isMissing)
        #expect(content.after.image == nil && !content.after.isMissing, "the second image is on its way")
        let again = try #require(await Self.compareContent(card, assets: assets))
        #expect(again == content, "an image is decoded once")
        let onMain = try #require(CardRows.compareContent(card, assets: assets, width: 500))
        #expect(!onMain.after.isMissing, "not decoded yet on the main thread: to come, never missing")
        let bare = Self.compare(before: "a", after: "b")
        #expect(CardRows.compareContent(bare, assets: assets, width: 500)?.caption == nil)
    }

    @Test func anImageThatCannotComeIsMissing() async throws {
        var card = Self.compare(before: "ast_cmp_gone_1", after: "ast_cmp_gone_2", width: 0, height: 0)
        let assets = CardAssets(failed: ["ast_cmp_gone_2"])

        let content = try #require(await Self.compareContent(card, assets: assets))

        #expect(!content.before.isMissing, "listed, it is on its way")
        #expect(content.after.isMissing, "an asset the chat could not fetch")
        #expect(content.aspect == nil, "a size the service could not read")

        card.assets.removeLast()
        let unlisted = try #require(await Self.compareContent(card, assets: CardAssets()))
        #expect(unlisted.after.isMissing, "an asset the card does not list never comes")
    }

    @Test func aComparisonCardDrawsBothImagesSideBySide() async throws {
        let card = Self.compare(before: "ast_cmp_card_1", after: "ast_cmp_card_2", labels: ("main", "fix"))
        let png = try Self.comparePNG(width: 76, height: 56)
        let context = CardContext(assets: CardAssets(ready: ["ast_cmp_card_1": png, "ast_cmp_card_2": png]))
        let entry = Self.entry(card)
        let locale = Self.english

        let laid = await Task.detached {
            CardRows.layout(entry, state: CardRowState(), context: context, width: 500, locale: locale)
        }.value

        #expect(texts(laid).contains("Sign-in button aligned") && texts(laid).contains("fix"))
        #expect(!texts(laid).contains { $0.hasPrefix("Before: shots") }, "the images, not the fallback")
        #expect(laid.imageCount == 2)
        #expect(laid.spokenText.contains("Before, main\nAfter, fix"))
        #expect(laid.hits.map(\.action) == [.command("card/compare/look/0"), .command("card/compare/look/1")])
        let symbol = laid.items.contains { item in
            if case .symbol(.compare, _, _, .textSecondary, _) = item { true } else { false }
        }
        #expect(symbol, "the header symbol of the element, grey")

        var unnamed = card
        unnamed.compare.after.assetID = ""
        #expect(texts(cardLayout(unnamed)).contains { $0.hasPrefix("Before: shots") }, "it draws its fallback")
    }

    @Test func aClickOnAnImageShowsTheImagesThereInQuickLook() async throws {
        let card = Self.compare(before: "ast_cmp_look_1", after: "ast_cmp_look_2")
        let png = try Self.comparePNG(width: 8, height: 8)
        let looks = CompareQuickLooks()
        func context(_ ready: [String: Data]) -> CardContext {
            CardContext(
                assets: CardAssets(ready: ready), quickLook: { ids, selected in looks.shown.append((ids, selected)) })
        }
        var state = CardRowState()
        let both = context(["ast_cmp_look_1": png, "ast_cmp_look_2": png])
        let after = context(["ast_cmp_look_2": png])
        let entry = Self.entry(card)

        let changed = await CardRows.perform("card/compare/look/1", entry: entry, state: &state, context: both)
        _ = await CardRows.perform("card/compare/look/0", entry: entry, state: &state, context: both)
        _ = await CardRows.perform("card/compare/look/1", entry: entry, state: &state, context: after)
        _ = await CardRows.perform("card/compare/look/0", entry: entry, state: &state, context: after)
        let key = await CardRows.perform(CardKey.digit(1), entry: entry, state: &state, context: both)

        #expect(!changed && !key && state == CardRowState(), "nothing the reader did to keep")
        let pair = ["ast_cmp_look_1", "ast_cmp_look_2"]
        #expect(looks.shown.map(\.0) == [pair, pair, ["ast_cmp_look_2"]])
        #expect(looks.shown.map(\.1) == [1, 0, 0], "the image clicked first; one not fetched shows nothing")
    }
}

/// CompareQuickLooks records what the chat was asked to show in Quick Look.
@MainActor
final class CompareQuickLooks {
    var shown: [([String], Int)] = []
}
