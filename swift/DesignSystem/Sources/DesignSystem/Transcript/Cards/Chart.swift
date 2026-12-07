import Foundation

#if os(macOS)
    import AppKit
#endif

/// ChartKind is how a chart draws its series.
public enum ChartKind: Sendable, Hashable {
    /// Each series is a line through its values, along the labels in their order.
    case line
    /// Each label is a group of bars rising from zero, one bar per series.
    case bar
}

/// ChartCardContent is what a chart card shows: up to four series of numbers over the same labels,
/// against one vertical axis.
public struct ChartCardContent: Sendable, Hashable {
    /// Series is one series of a chart: what it measures, and its value at each label.
    public struct Series: Sendable, Hashable {
        /// What the series measures, as the legend and the end of its line name it; empty for the
        /// one series of a chart, which its title names.
        public var name: String
        /// The values, one per label, in the order of the labels.
        public var values: [Double]

        public init(name: String = "", values: [Double]) {
            self.name = name
            self.values = values
        }
    }

    /// The most series a chart draws: its colors go in a fixed order, never cycled, and past four
    /// they no longer stay apart for every reader.
    public static let maximumSeries = 4

    /// How the series are drawn.
    public let kind: ChartKind
    /// The points along the horizontal axis, in order.
    public let labels: [String]
    /// The series, in the order of their colors: the first four that hold a finite value per label.
    public let series: [Series]
    /// The unit every value shares, such as ms or %; empty for none.
    public let unit: String

    /// The content of a chart. A series without exactly one finite value per label is left out, as
    /// are the series past the fourth.
    public init(kind: ChartKind, labels: [String], series: [Series], unit: String = "") {
        self.kind = kind
        self.labels = labels
        self.series = Array(
            series.filter { $0.values.count == labels.count && $0.values.allSatisfy(\.isFinite) }
                .prefix(Self.maximumSeries))
        self.unit = unit.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether there is nothing to draw: no label or no series.
    public var isEmpty: Bool { labels.isEmpty || series.isEmpty }
}

#if os(macOS)
    extension ConversationLayouts {
        private static let chartPointPrefix = "card/chart/point/"

        /// The command a click on the point at index of a chart runs: it pins the point, whose values
        /// the legend then says, or lets go of it.
        public static func chartPointCommand(_ index: Int) -> String {
            "\(chartPointPrefix)\(index)"
        }

        /// The index of the point a command of `chartPointCommand` names; nil for another command.
        public static func chartPoint(of command: String) -> Int? {
            guard command.hasPrefix(chartPointPrefix) else { return nil }
            return Int(command.dropFirst(chartPointPrefix.count))
        }

        /// The body of a chart card: one axis on the left, its round ticks written with the unit,
        /// faint lines across the plot at each, and the labels under it, as many as fit. A line
        /// chart draws each series as a line in its color, named at its end; a bar chart, a group of
        /// bars from zero per label. A legend under it names each series by a swatch of its color
        /// and gives its value at a point: the point pinned, else the last one of a line chart. A
        /// pinned point is marked by a dashed line through a line chart, by a faint column behind
        /// the bars of a bar chart. Each point is a hit across the plot, whose tooltip and spoken
        /// text say its values, and whose click pins it, or lets go of it. VoiceOver reads the body
        /// as `chartSpokenText`: what the chart is, then where each series goes.
        public static func chartBody(
            _ content: ChartCardContent, width: CGFloat, locale: Locale, pinned: Int? = nil
        ) -> RowLayout {
            guard !content.isEmpty else { return .empty(width: width) }
            let point = pinned.flatMap { content.labels.indices.contains($0) ? $0 : nil }
            var result = ChartLayout(content, width: width, locale: locale, pinned: point).layout()
            result.accessibilityLabel = chartSpokenText(content, locale: locale)
            return result
        }

        /// What VoiceOver says of the body of a chart, in place of its texts: its kind and its size,
        /// then a line per series, from its first value to its last for a line chart, its lowest and
        /// its highest with their labels.
        private static func chartSpokenText(_ content: ChartCardContent, locale: Locale) -> String {
            let words = ChartWords(unit: content.unit, locale: locale)
            let kind: LocalizedStringResource =
                switch content.kind {
                case .line: LocalizedStringResource("Line chart", table: "CardChart", bundle: #bundle)
                case .bar: LocalizedStringResource("Bar chart", table: "CardChart", bundle: #bundle)
                }
            let size = AccessibilityText.sentence([
                kind.string(in: locale),
                LocalizedStringResource("\(content.series.count) series", table: "CardChart", bundle: #bundle)
                    .string(in: locale),
                LocalizedStringResource("\(content.labels.count) points", table: "CardChart", bundle: #bundle)
                    .string(in: locale),
            ])
            let lines = content.series.map { series in
                AccessibilityText.sentence([
                    series.name, content.kind == .line ? words.span(series) : nil,
                    words.extreme(series, labels: content.labels, highest: false),
                    words.extreme(series, labels: content.labels, highest: true),
                ])
            }
            return ([size] + lines).joined(separator: "\n")
        }
    }

    extension ChartCardContent {
        /// The colors of the series, in their fixed order.
        static let seriesColors: [NativeColor] = [.chartSeries1, .chartSeries2, .chartSeries3, .chartSeries4]
    }

    /// ChartWords writes the numbers of a chart in the language of its reader, with its unit: the
    /// drawing, the tooltips and VoiceOver read the same words.
    struct ChartWords {
        let unit: String
        let locale: Locale

        /// A value as the legend and the tooltips write it: up to two decimals, three significant
        /// digits under one, so that a small value never reads as zero.
        func value(_ value: Double) -> String {
            let precision: NumberFormatStyleConfiguration.Precision =
                abs(value) >= 1 || value == 0 ? .fractionLength(0...2) : .significantDigits(1...3)
            return written(value, precision: precision, compact: false)
        }

        /// A tick of the axis, with as many decimals as its step needs; past ten thousand, in the
        /// short notation of the reader, such as 12K.
        func tick(_ value: Double, scale: ChartScale) -> String {
            written(value, precision: .fractionLength(0...scale.fractionDigits), compact: scale.isLarge)
        }

        private func written(
            _ value: Double, precision: NumberFormatStyleConfiguration.Precision, compact: Bool
        ) -> String {
            if unit == "%" {
                return (value / 100).formatted(.percent.precision(precision).locale(locale))
            }
            let number =
                compact
                ? value.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(locale))
                : value.formatted(.number.precision(precision).locale(locale))
            // A non-breaking space keeps a value and its unit on one line.
            return unit.isEmpty ? number : number + "\u{00A0}" + unit
        }

        /// The values of every series at a point, each after the name of its series when it has one.
        func values(at index: Int, of content: ChartCardContent) -> [String] {
            content.series.map { series in
                let value = value(series.values[index])
                return series.name.isEmpty ? value : "\(series.name) \(value)"
            }
        }

        /// From the first value of a series to its last.
        func span(_ series: ChartCardContent.Series) -> String? {
            guard let first = series.values.first, let last = series.values.last else { return nil }
            let text = LocalizedStringResource(
                "from \(value(first)) to \(value(last))", table: "CardChart", bundle: #bundle)
            return text.string(in: locale)
        }

        /// The lowest or the highest value of a series, with the label it stands at.
        func extreme(_ series: ChartCardContent.Series, labels: [String], highest: Bool) -> String? {
            let values = series.values.enumerated()
            guard
                let found = highest
                    ? values.max(by: { $0.element < $1.element }) : values.min(by: { $0.element < $1.element })
            else { return nil }
            let value = value(found.element)
            let label = labels[found.offset]
            let text =
                highest
                ? LocalizedStringResource("highest \(value) (\(label))", table: "CardChart", bundle: #bundle)
                : LocalizedStringResource("lowest \(value) (\(label))", table: "CardChart", bundle: #bundle)
            return text.string(in: locale)
        }
    }

    /// ChartScale is the one axis of a chart: round ticks from below its lowest value to above its
    /// highest, from zero for bars, about four steps apart.
    struct ChartScale {
        /// The value at the bottom of the plot, and at its top.
        let low: Double
        let high: Double
        /// The value between two ticks; zero for an axis of one tick.
        let step: Double
        /// The decimals a tick needs.
        let fractionDigits: Int
        /// The steps between the bottom tick and the top one.
        private let stepCount: Int

        /// The steps the axis aims at.
        private static let steps = 4.0
        /// The most steps an axis takes: far more than its rounding ever makes.
        private static let maximumSteps = 100.0

        init(_ values: [Double], fromZero: Bool) {
            var lowest = values.min() ?? 0
            var highest = values.max() ?? 0
            if fromZero {
                lowest = min(lowest, 0)
                highest = max(highest, 0)
            }
            let bottom = lowest
            let top = highest
            if highest - lowest <= 0 {
                // A flat series still has an axis around its value.
                let pad = lowest == 0 ? 1 : abs(lowest) / 10
                if !fromZero || lowest < 0 { lowest -= pad }
                if !fromZero || highest >= 0 { highest += pad }
            }
            let rough = (highest - lowest) / Self.steps
            let exponent = (log10(rough)).rounded(.down)
            let magnitude = pow(10, exponent)
            let ratio = rough / magnitude
            let nice: Double =
                switch ratio {
                case ...1: 1
                case ...2: 2
                case ...2.5: 2.5
                case ...5: 5
                default: 10
                }
            let step = nice * magnitude
            let low = (lowest / step).rounded(.down) * step
            let high = (highest / step).rounded(.up) * step
            let count = ((high - low) / step).rounded()
            guard
                [rough, exponent, ratio, step, low, high, count].allSatisfy(\.isFinite), step > 0,
                count >= 1, count <= Self.maximumSteps
            else {
                // Values near the ends of the range of a number overflow the rounding: the axis then
                // holds them from the lowest to the highest, with one tick under them.
                self.low = bottom.isFinite ? bottom : 0
                self.high = top.isFinite ? top : self.low
                self.step = 0
                fractionDigits = 0
                stepCount = 0
                return
            }
            self.step = step
            self.low = low
            self.high = high
            stepCount = Int(count)
            // A step finer than a trillionth still writes twelve decimals: an axis has no use for more.
            fractionDigits = min(max(0, Int(-exponent) + (nice == 2.5 ? 1 : 0)), 12)
        }

        /// The ticks, from the bottom up, each a whole number of steps.
        var ticks: [Double] {
            guard step > 0 else { return [low] }
            return (0...stepCount).map { index in
                let tick = ((low + Double(index) * step) / step).rounded() * step
                return tick == 0 ? 0 : tick
            }
        }

        /// Whether the ticks are written short, past ten thousand.
        var isLarge: Bool { max(abs(low), abs(high)) >= 10_000 }

        /// Where a value stands in plot, from its bottom up; in its middle for an axis without height.
        func y(_ value: Double, in plot: CGRect) -> CGFloat {
            // Halved, the distances hold between the ends of the range of a number without overflowing.
            let span = high / 2 - low / 2
            guard span > 0, span.isFinite else { return plot.midY }
            return plot.maxY - CGFloat((value / 2 - low / 2) / span) * plot.height
        }
    }

#endif
