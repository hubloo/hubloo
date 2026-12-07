import DesignSystem
import FeatureTesting
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The images of the assets of the cards whose bytes never decode: the chat tells them once and lays
/// their rows out again.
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
}
