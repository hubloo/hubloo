import DesignSystem
import FeatureTesting
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The images of the assets of the cards whose bytes never decode, as bytes of another type than
/// their card declares: the chat tells them once and lays their rows out again, and every element
/// draws them as an asset it could not fetch.
extension CardRowsTests {
    @Test func anImageThatNeverDecodesIsToldAndItsRowLaidOutAgain() async throws {
        var shot = Self.migration
        shot.assets = [
            .with {
                $0.assetID = "ast_garbled"
                $0.mediaType = "image/png"
            }
        ]
        var builder = ItemBuilder()
        builder.card(shot)
        let (model, _) = model(builder.items)
        model.fetchAsset = { _, _ in Data("no image".utf8) }
        let controller = controller(of: model)
        await eventually("the bytes arrive") {
            controller.infos["itm_1"]?.state.cardContext.assets.ready == ["ast_garbled"]
        }
        let arrived = try #require(controller.infos["itm_1"]?.state.cardContext.assets)
        #expect(arrived.undecodable.isEmpty, "no layout asked for the image before it came")

        #expect(arrived.image("ast_garbled", maxPixelSize: 8) == nil, "the main thread never decodes")

        await eventually("the decode that failed lays the row out again") {
            controller.infos["itm_1"]?.state.cardContext.assets.undecodable == ["ast_garbled"]
        }
        let told = try #require(controller.infos["itm_1"]?.state.cardContext.assets)
        #expect(told != arrived)
        #expect(await Task.detached { told.image("ast_garbled", maxPixelSize: 8) }.value == nil, "nor off it")
        model.close()
    }

    @Test func anImageDecodesOnlyAsTheMediaTypeItsCardDeclares() async throws {
        var shot = Self.migration
        shot.assets = [("ast_declared_jpeg", "image/jpeg"), ("ast_declared_png", "image/png")].map { asset in
            .with {
                $0.assetID = asset.0
                $0.mediaType = asset.1
            }
        }
        var builder = ItemBuilder()
        builder.card(shot)
        let (model, _) = model(builder.items)
        let fetches = AssetFetches()
        model.fetchAsset = { try await fetches.fetch($0, $1) }
        let controller = controller(of: model)
        let coming = try #require(controller.infos["itm_1"]?.state.cardContext.assets)
        #expect(coming.image("ast_declared_jpeg", maxPixelSize: 8) == nil, "asked before it comes")
        #expect(coming.image("ast_declared_png", maxPixelSize: 8) == nil)

        fetches.release()
        await eventually("the bytes of a PNG arrive for both") {
            controller.infos["itm_1"]?.state.cardContext.assets.ready == ["ast_declared_jpeg", "ast_declared_png"]
        }

        let assets = try #require(controller.infos["itm_1"]?.state.cardContext.assets)
        #expect(assets.undecodable == ["ast_declared_jpeg"], "a PNG declared a JPEG never decodes")
        #expect(assets.image("ast_declared_jpeg", maxPixelSize: 8) == nil)
        #expect(assets.image("ast_declared_png", maxPixelSize: 8) != nil, "a PNG declared a PNG decodes")
        model.close()
    }

    @Test func everyElementDrawsAnImageThatNeverDecodesAsOneItCouldNotFetch() async throws {
        let garbled = Data("no image".utf8)
        func assets(_ ids: [String], session: String) -> CardAssets {
            CardAssets(
                ready: Dictionary(uniqueKeysWithValues: ids.map { ($0, garbled) }), undecodable: Set(ids),
                machineID: "m", sessionID: session)
        }
        let image = Self.imageCard([("ast_never", "")], assets: [Self.asset("ast_never", "image/png")])
        let choice = Self.entry(Self.choice("crd_never", previews: ["ast_never"]))
        let compare = Self.compare(before: "ast_never", after: "ast_never_2")
        let summary = Self.summary
        let deck = Self.deck([Self.slide(.image, "", image: "ast_1")])
        let imageAssets = assets(["ast_never"], session: "ses_never_image")
        let choiceContext = CardContext(assets: assets(["ast_never"], session: "ses_never_choice"))
        let summaryAssets = assets(["ast_shot"], session: "ses_never_summary")

        let drawnImage = await Task.detached { CardRows.imageContent(image, assets: imageAssets) }.value
        let drawnChoice = await Task.detached {
            CardRows.choiceContent(choice, state: CardRowState(), context: choiceContext, width: 500)
        }.value
        let drawnCompare = await Self.compareContent(
            compare, assets: assets(["ast_never", "ast_never_2"], session: "ses_never_compare"))
        let drawnSummary = await Task.detached { CardRows.summaryContent(summary, assets: summaryAssets) }.value
        let drawnSlide = await Self.picture(deck, assets: assets(["ast_1"], session: "ses_never_deck"))

        #expect(try #require(drawnImage).images.map(\.picture) == [.failed])
        #expect(drawnChoice.options[0].preview == .missing)
        #expect(drawnCompare?.before.isMissing == true && drawnCompare?.after.isMissing == true)
        #expect(drawnSummary.images[0].isMissing)
        #expect(drawnSlide?.isMissing == true && drawnSlide?.image == nil)
    }
}
