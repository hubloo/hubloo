import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `compare_images` (`CompareCard`), mapped onto the design system: its two images side
/// by side, asked at the size they are drawn, which a click shows in Quick Look. It hosts no view
/// and sends no answer.
extension CardRows {
    /// The compare card laid out at width, in the state the reader left it in.
    static func compare(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = compareContent(entry.card, assets: context.assets, width: width) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        return ConversationLayouts.card(
            header: header(entry, default: .compare), state: displayState(entry, locale: locale), isOpen: state.isOpen,
            isSending: state.isSending, buttons: [], actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.compareBody(content, width: $0, locale: locale) }
    }

    /// The two images of a compare card as the design system draws them, each asked at the size the
    /// card laid out at width draws it, so it is decoded at that size as it arrives; nil for a card
    /// that names no asset for one of them, which draws its fallback. An image the chat could not
    /// fetch, whose bytes never decode, or that the card does not list, is missing; one fetched but
    /// not decoded yet, as on the main thread, is still to come.
    static func compareContent(_ card: Hubloo_V1_Card, assets: CardAssets, width: CGFloat) -> CompareCardContent? {
        let compare = card.compare
        guard !compare.before.assetID.isEmpty, !compare.after.assetID.isEmpty else { return nil }
        let listed = [compare.before.assetID, compare.after.assetID].compactMap { id in
            card.assets.first { $0.assetID == id }
        }
        let sized = listed.first { $0.width > 0 && $0.height > 0 }
        let aspect = sized.map { CGFloat($0.width) / CGFloat($0.height) }
        let pixels = ConversationLayouts.compareImagePixels(aspect: aspect, cardWidth: width)
        func side(_ image: Hubloo_V1_CompareImage) -> CompareCardContent.Side {
            let id = image.assetID
            let isListed = listed.contains { $0.assetID == id }
            return CompareCardContent.Side(
                label: image.label.isEmpty ? nil : image.label,
                image: isListed ? assets.image(id, maxPixelSize: pixels) : nil,
                isMissing: !isListed || assets.failed.contains(id) || assets.undecodable.contains(id))
        }
        return CompareCardContent(
            before: side(compare.before), after: side(compare.after),
            caption: compare.caption.isEmpty ? nil : compare.caption, aspect: aspect)
    }

    /// The view the compare card hosts in its slot: none.
    @MainActor
    static func compareView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the compare card sends: none.
    static func compareAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the compare card: a click on one of its images shows the images fetched in
    /// Quick Look, that one first. It changes no state, and takes no key.
    @MainActor
    static func performCompare(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        let compare = entry.card.compare
        let ids = [compare.before.assetID, compare.after.assetID]
        guard let index = ids.indices.first(where: { command == ConversationLayouts.compareLookCommand($0) }) else {
            return false
        }
        let shown = ids.filter { !$0.isEmpty && context.assets.ready.contains($0) }
        guard let selected = shown.firstIndex(of: ids[index]) else { return false }
        await context.quickLook(shown, selected: selected)
        return false
    }
}
