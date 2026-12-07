import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_chart` (`ChartCard`), mapped onto the design system: its series drawn as lines
/// or bars against one axis, each point a hit whose click pins it, which the state of the card keeps,
/// so the legend says its values. It hosts no view and sends no answer.
extension CardRows {
    /// The key of `CardRowState.element` holding the index of the point pinned.
    static let chartPointKey = "point"

    /// The chart card laid out at width, in the state the reader left it in.
    static func chart(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = chartContent(entry.card.chart) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        let pinned = chartPinned(state)
        return ConversationLayouts.card(
            header: header(entry, default: .chart), state: displayState(entry, locale: locale), isOpen: state.isOpen,
            isSending: state.isSending, buttons: [], actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.chartBody(content, width: $0, locale: locale, pinned: pinned) }
    }

    /// The series of a chart as the design system draws them; nil for one without a label or a
    /// series holding a value per label, which draws its fallback. A kind this app does not know
    /// draws lines.
    static func chartContent(_ chart: Hubloo_V1_ChartCard) -> ChartCardContent? {
        let content = ChartCardContent(
            kind: chart.kind == .bar ? .bar : .line, labels: chart.labels,
            series: chart.series.map { ChartCardContent.Series(name: $0.name, values: $0.values) }, unit: chart.unit)
        return content.isEmpty ? nil : content
    }

    /// The index of the point the reader pinned, nil for none.
    static func chartPinned(_ state: CardRowState) -> Int? {
        state.element[chartPointKey].flatMap { Int($0) }
    }

    /// The view the chart card hosts in its slot: none.
    @MainActor
    static func chartView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the chart card sends: none.
    static func chartAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the chart card: a click on a point pins it, or lets go of it when it is
    /// the one pinned. A point the chart does not have changes nothing.
    @MainActor
    static func performChart(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        guard let index = ConversationLayouts.chartPoint(of: command), entry.card.chart.labels.indices.contains(index)
        else { return false }
        state.element[chartPointKey] = chartPinned(state) == index ? nil : String(index)
        return true
    }
}
