import DesignSystem
import FeatureTesting
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Chat
@testable import Kit

/// The image card: its images mapped onto the design system with what arrived of their assets, an
/// image the app cannot decode left out, and the clicks that open them.
extension CardRowsTests {
    /// The bytes of a grey PNG of width by height pixels.
    static func png(_ width: Int, _ height: Int) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// An asset of a card.
    static func asset(_ id: String, _ mediaType: String, width: Int32 = 0, height: Int32 = 0) -> Hubloo_V1_CardAsset {
        .with {
            $0.assetID = id
            $0.mediaType = mediaType
            $0.width = width
            $0.height = height
            $0.name = "\(id).file"
        }
    }

    /// A card of `show_image` showing the images of the assets given, by their ids and captions.
    static func imageCard(_ images: [(String, String)], assets: [Hubloo_V1_CardAsset]) -> Hubloo_V1_Card {
        .with {
            $0.cardID = "crd_5"
            $0.toolName = "show_image"
            $0.title = "The sign-up screens"
            $0.fallbackText = "shots/welcome.png: Welcome"
            $0.symbol = "photo"
            $0.state = .shown
            $0.assets = assets
            $0.image = .with {
                $0.images = images.map { image in
                    .with {
                        $0.assetID = image.0
                        $0.caption = image.1
                    }
                }
            }
        }
    }

    // Off the main thread, as the chat lays rows out: there an image is decoded as it is read.
    @Test func anImageCardMapsItsImagesAndLeavesOutWhatTheAppCannotDecode() async throws {
        let card = Self.imageCard(
            [
                ("ast_map_png", "Welcome"), ("ast_map_svg", "Logo"), ("ast_map_jpeg", ""), ("ast_map_gone", "Lost"),
                ("ast_map_heic", "Photo"),
            ],
            assets: [
                Self.asset("ast_map_png", "image/png", width: 40, height: 80),
                Self.asset("ast_map_svg", "image/svg+xml"),
                Self.asset("ast_map_jpeg", "image/jpeg", width: 30, height: 20),
                Self.asset("ast_map_heic", "image/heic"),
            ])
        let assets = CardAssets(
            ready: ["ast_map_png": try Self.png(40, 80)], failed: ["ast_map_heic"], machineID: "m",
            sessionID: "ses_map")

        let mapped = await Task.detached { CardRows.imageContent(card, assets: assets) }.value
        let content = try #require(mapped)

        #expect(content.images.map(\.name) == ["ast_map_png.file", "ast_map_jpeg.file", "ast_map_heic.file"])
        #expect(content.images.map(\.caption) == ["Welcome", nil, "Photo"], "an empty caption is none")
        #expect(content.images.map(\.pixelWidth) == [40, 30, 0])
        guard case .ready(let image) = content.images[0].picture else {
            Issue.record("the image arrived but is not drawn")
            return
        }
        #expect(image.image.width == 40 && image.image.height == 80)
        #expect(content.images[1].picture == .loading, "still on its way")
        #expect(content.images[2].picture == .failed)
        #expect(
            CardRows.imageAssets(card).map(\.asset.assetID) == ["ast_map_png", "ast_map_jpeg", "ast_map_heic"],
            "an SVG and an image without its asset are left out")
    }

    @Test func bytesThatAreNoImageEndFailedRatherThanOnTheirWay() async throws {
        let card = Self.imageCard(
            [("ast_img_garbled", "Welcome")],
            assets: [Self.asset("ast_img_garbled", "image/png", width: 40, height: 80)])
        var builder = ItemBuilder()
        builder.card(card)
        let (model, _) = model(builder.items)
        model.fetchAsset = { _, _ in Data("no image".utf8) }
        let controller = controller(of: model)

        await eventually("the chat tells the bytes that never decode") {
            controller.infos["itm_1"]?.state.cardContext.assets.undecodable == ["ast_img_garbled"]
        }
        let assets = try #require(controller.infos["itm_1"]?.state.cardContext.assets)
        let mapped = await Task.detached { CardRows.imageContent(card, assets: assets) }.value

        #expect(try #require(mapped).images.map(\.picture) == [.failed])
        model.close()
    }

    @Test func anImageCardDrawsItsImagesAndOpensThem() async throws {
        let card = Self.imageCard(
            [("ast_draw_1", "Welcome"), ("ast_draw_2", "Email")],
            assets: [
                Self.asset("ast_draw_1", "image/png", width: 40, height: 80),
                Self.asset("ast_draw_2", "image/png", width: 40, height: 80),
            ])
        let data = try Self.png(40, 80)
        let context = CardContext(
            assets: CardAssets(
                ready: ["ast_draw_1": data, "ast_draw_2": data], machineID: "m", sessionID: "ses_draw"))

        let entry = Self.entry(card)
        let locale = Self.english
        let laid = await Task.detached {
            CardRows.layout(entry, state: CardRowState(), context: context, width: 500, locale: locale)
        }.value

        #expect(laid.imageCount == 2)
        #expect(texts(laid).contains("The sign-up screens") && texts(laid).contains("· 2 images"))
        #expect(texts(laid).contains("Welcome") && !texts(laid).contains("shots/welcome.png: Welcome"))
        #expect(hit(ConversationLayouts.imageOpenCommand(0), in: laid) != nil)
        #expect(hit(ConversationLayouts.imageOpenCommand(1), in: laid) != nil)
        #expect(laid.spokenText.hasSuffix("Welcome\nEmail"))

        let coming = cardLayout(card)
        #expect(coming.imageCount == 0 && coming.hits.isEmpty, "nothing opens before it arrives")
    }

    @Test func anImageCardWithoutAnImageTheAppDrawsDrawsItsFallback() {
        let card = Self.imageCard([("ast_svg", "Logo")], assets: [Self.asset("ast_svg", "image/svg+xml")])

        let laid = cardLayout(card)

        #expect(CardRows.imageContent(card, assets: CardAssets()) == nil)
        #expect(texts(laid) == ["The sign-up screens", "shots/welcome.png: Welcome"])
    }

    /// What a context showed in Quick Look.
    @MainActor
    final class QuickLooks {
        var shown: [([String], Int)] = []
    }

    @MainActor
    @Test func aClickOnAnImageShowsTheImagesInQuickLookAndChangesNothingTheCardShows() async {
        let card = Self.imageCard(
            [("ast_click_1", "Welcome"), ("ast_click_svg", "Logo"), ("ast_click_2", "Email")],
            assets: [
                Self.asset("ast_click_1", "image/png"), Self.asset("ast_click_svg", "image/svg+xml"),
                Self.asset("ast_click_2", "image/png"),
            ])
        let looks = QuickLooks()
        let context = CardContext(quickLook: { ids, selected in looks.shown.append((ids, selected)) })
        var state = CardRowState()

        let opened = await CardRows.perform(
            ConversationLayouts.imageOpenCommand(1), entry: Self.entry(card), state: &state, context: context)
        let past = await CardRows.perform(
            ConversationLayouts.imageOpenCommand(2), entry: Self.entry(card), state: &state, context: context)
        let other = await CardRows.perform("card/other", entry: Self.entry(card), state: &state, context: context)

        #expect(!opened && !past && !other)
        #expect(state == CardRowState())
        #expect(looks.shown.count == 1, "only an image the card draws opens")
        #expect(looks.shown.first?.0 == ["ast_click_1", "ast_click_2"] && looks.shown.first?.1 == 1)
    }
}
