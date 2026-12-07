import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `complete_session` (`SummaryCard`), mapped onto the design system: the summary of the
/// agent, the changes the service counted, the tests, the pull request, the images of the result as
/// they arrive, and what is left to do, under a title the app words. It hosts no view and sends no
/// answer; its commands fold a long summary and show an image in Quick Look.
extension CardRows {
    /// The key of `CardRowState.element` that says the reader unfolded a long summary.
    static let summaryShowsAll = "showsAll"

    /// The summary card laid out at width, in the state the reader left it in.
    static func summary(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        let content = summaryContent(entry.card, assets: context.assets)
        let header = CardHeader(
            symbol: symbol(of: entry.card, default: .summary), title: ConversationLayouts.summaryTitle(locale: locale))
        let showsAll = state.element[summaryShowsAll] != nil
        return ConversationLayouts.card(
            header: header, state: displayState(entry, locale: locale), isOpen: state.isOpen,
            isSending: state.isSending,
            buttons: [], actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.summaryBody(content, showsAll: showsAll, width: $0, locale: locale) }
    }

    /// What a summary card shows as the design system draws it. An image takes the asset the body
    /// names among the assets of the card, drawn once it is fetched and missing when it cannot be or
    /// its bytes never decode; a link without an address is dropped.
    static func summaryContent(_ card: Hubloo_V1_Card, assets: CardAssets) -> SummaryCardContent {
        let summary = card.summary
        let changes =
            summary.hasChanges
            ? SummaryCardContent.Changes(
                files: Int(summary.changes.files), added: Int(summary.changes.added),
                removed: Int(summary.changes.removed), isTruncated: summary.changes.truncated) : nil
        let tests =
            summary.hasTests
            ? SummaryCardContent.Tests(
                passed: Int(summary.tests.passed), failed: Int(summary.tests.failed),
                skipped: Int(summary.tests.skipped)) : nil
        let pullRequest =
            summary.hasPullRequest
            ? URL(string: summary.pullRequest.url).map {
                SummaryCardContent.Link(label: summary.pullRequest.label, url: $0)
            } : nil
        let images = summary.images.map { shown in
            let asset = card.assets.first { $0.assetID == shown.assetID }
            let aspect = asset.flatMap { $0.width > 0 && $0.height > 0 ? CGFloat($0.width) / CGFloat($0.height) : nil }
            return SummaryCardContent.Image(
                image: assets.image(shown.assetID, maxPixelSize: RowImages.maxPixelSize), aspect: aspect,
                isMissing: asset == nil || assets.failed.contains(shown.assetID)
                    || assets.undecodable.contains(shown.assetID),
                caption: shown.caption.isEmpty ? nil : shown.caption)
        }
        return SummaryCardContent(
            summary: summary.summary.isEmpty ? card.fallbackText : summary.summary, changes: changes, tests: tests,
            pullRequest: pullRequest, images: images, followUps: summary.followUps)
    }

    /// The view the summary card hosts in its slot: none.
    @MainActor
    static func summaryView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the summary card sends: none.
    static func summaryAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the summary card: the fold shows a long summary whole or cut, and a click on
    /// an image shows the images the card lists in Quick Look, that one first. Returns whether the
    /// state changed: the fold alone changes it.
    @MainActor
    static func performSummary(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        if command == SummaryCardContent.foldCommand {
            state.element[summaryShowsAll] = state.element[summaryShowsAll] == nil ? "1" : nil
            return true
        }
        guard let index = SummaryCardContent.imageIndex(of: command) else { return false }
        let listed = Set(entry.card.assets.map(\.assetID))
        let shown = entry.card.summary.images.enumerated().filter { listed.contains($0.element.assetID) }
        if let selected = shown.firstIndex(where: { $0.offset == index }) {
            await context.quickLook(shown.map(\.element.assetID), selected: selected)
        }
        return false
    }
}
