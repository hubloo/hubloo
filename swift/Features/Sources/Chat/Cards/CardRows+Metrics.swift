import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_metrics` (`MetricsCard`), mapped onto the design system: its figures drawn as
/// tiles side by side, what their deltas compare with in the tag of its header. It hosts no view,
/// sends no answer and takes no command of its own.
extension CardRows {
    /// The most digits after the decimal point a figure is written with, as the service caps them.
    static let metricsMaximumDecimals = 6

    /// The metrics card laid out at width, in the state the reader left it in.
    static func metrics(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = metricsContent(entry.card.metrics) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        return ConversationLayouts.card(
            header: header(entry, default: .metrics, tag: ConversationLayouts.metricsTag(content, locale: locale)),
            state: displayState(entry, locale: locale), isOpen: state.isOpen, isSending: state.isSending, buttons: [],
            actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.metricsBody(content, width: $0, locale: locale) }
    }

    /// The figures of a metrics card as the design system draws them; nil for one without a figure,
    /// which draws its fallback.
    static func metricsContent(_ metrics: Hubloo_V1_MetricsCard) -> MetricsCardContent? {
        guard !metrics.tiles.isEmpty else { return nil }
        let tiles = metrics.tiles.map { tile in
            MetricsCardContent.Tile(
                label: tile.label, value: tile.value, unit: tile.unit.isEmpty ? nil : tile.unit,
                decimals: min(max(Int(tile.decimals), 0), metricsMaximumDecimals),
                delta: tile.hasDelta ? tile.delta : nil, better: metricsBetter(tile.better), history: tile.history)
        }
        return MetricsCardContent(tiles: tiles, baseline: metrics.baseline.isEmpty ? nil : metrics.baseline)
    }

    /// Which way of a figure is good news, as the card says; neither for none or for a way this app
    /// does not know.
    static func metricsBetter(_ better: Hubloo_V1_MetricsBetter) -> MetricsBetter {
        switch better {
        case .higher: .higher
        case .lower: .lower
        case .unspecified, .UNRECOGNIZED: .neither
        }
    }

    /// The view the metrics card hosts in its slot: none.
    @MainActor
    static func metricsView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the metrics card sends: none.
    static func metricsAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the metrics card: it takes none.
    @MainActor
    static func performMetrics(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        false
    }
}
