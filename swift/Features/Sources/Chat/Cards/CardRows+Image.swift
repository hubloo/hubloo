import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_image` (`ImageCard`), mapped onto the design system: its images, each drawn
/// once its asset arrived, a lone one with its size in pixels in the header and a gallery with its
/// count. A click on an image shows the images of the card in Quick Look. An image of a type the
/// app does not decode, as an SVG, is left out, and a card left with none draws its fallback. It
/// hosts no view and sends no answer.
extension CardRows {
    /// The media types of the images the card draws: those the rows of the app decode.
    static let imageMediaTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp", "image/heic"]

    /// The image card laid out at width, in the state the reader left it in.
    static func image(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = imageContent(entry.card, assets: context.assets) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        return ConversationLayouts.card(
            header: header(entry, default: .photo, tag: ConversationLayouts.imageTag(content, locale: locale)),
            state: displayState(entry, locale: locale), isOpen: state.isOpen, isSending: state.isSending, buttons: [],
            actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.imageBody(content, width: $0, locale: locale) }
    }

    /// The images of a card as the design system draws them, with what arrived of their assets;
    /// nil for a card without an image the app draws.
    static func imageContent(_ card: Hubloo_V1_Card, assets: CardAssets) -> ImageCardContent? {
        let drawn = imageAssets(card)
        guard !drawn.isEmpty else { return nil }
        return ImageCardContent(
            images: drawn.map { image, asset in
                ImageCardContent.Image(
                    caption: image.caption.isEmpty ? nil : image.caption, name: asset.name,
                    pixelWidth: Int(asset.width), pixelHeight: Int(asset.height),
                    picture: imagePicture(asset, count: drawn.count, assets: assets))
            })
    }

    /// The images of a card the app draws, each with its asset, in their order: an image whose
    /// asset the card does not list, or of a type the app does not decode, is left out.
    static func imageAssets(_ card: Hubloo_V1_Card) -> [(image: Hubloo_V1_ImageCardImage, asset: Hubloo_V1_CardAsset)] {
        let assets = Dictionary(card.assets.map { ($0.assetID, $0) }, uniquingKeysWith: { first, _ in first })
        return card.image.images.compactMap { image in
            guard let asset = assets[image.assetID], imageMediaTypes.contains(asset.mediaType) else { return nil }
            return (image, asset)
        }
    }

    /// Where the image of an asset stands: lost when it could not be fetched or its bytes never
    /// decode, on its way until it is decoded at the size a card of count images draws it, which it
    /// is asked at before it arrives.
    private static func imagePicture(
        _ asset: Hubloo_V1_CardAsset, count: Int, assets: CardAssets
    ) -> ImageCardContent.Picture {
        if assets.failed.contains(asset.assetID) || assets.undecodable.contains(asset.assetID) { return .failed }
        let pixels = ConversationLayouts.imagePixelSize(
            pixelWidth: Int(asset.width), pixelHeight: Int(asset.height), count: count)
        return assets.image(asset.assetID, maxPixelSize: pixels).map { .ready($0) } ?? .loading
    }

    /// The view the image card hosts in its slot: none.
    @MainActor
    static func imageView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the image card sends: none.
    static func imageAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the image card: a click on an image shows the images of the card in Quick
    /// Look, that one first. It changes nothing the card shows.
    @MainActor
    static func performImage(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        let assetIDs = imageAssets(entry.card).map(\.asset.assetID)
        guard let index = ConversationLayouts.imageIndex(opening: command), assetIDs.indices.contains(index) else {
            return false
        }
        await context.quickLook(assetIDs, selected: index)
        return false
    }
}
