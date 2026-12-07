import Foundation

#if os(macOS)
    import AppKit
#endif

/// MetricsBetter is which way of a figure is good news, which gives the delta of the figure its
/// tone.
public enum MetricsBetter: Sendable, Hashable, CaseIterable {
    /// Neither way: the delta is grey.
    case neither
    /// A higher figure is good news, as for a coverage.
    case higher
    /// A lower figure is good news, as for a duration.
    case lower
}

/// MetricsCardContent is what a metrics card shows: a few figures side by side, each a tile with
/// how it changed.
public struct MetricsCardContent: Sendable, Hashable {
    /// Tile is one figure of a metrics card.
    public struct Tile: Sendable, Hashable {
        /// What the figure measures, in a few words.
        public var label: String
        /// The figure.
        public var value: Double
        /// The unit the figure and its delta are written in, such as s or MB; nil for a count. The
        /// delta of a percentage is written in points.
        public var unit: String?
        /// How many digits after the decimal point the figure and its delta are written with.
        public var decimals: Int
        /// How much the figure changed since the baseline, in its unit; nil when it is not compared.
        public var delta: Double?
        /// Which way of the figure is good news: the tone of the delta.
        public var better: MetricsBetter
        /// The figure over time, oldest first, drawn as a small grey line under the tile when every
        /// tile of the card has one of two values or more.
        public var history: [Double]

        public init(
            label: String, value: Double, unit: String? = nil, decimals: Int = 0, delta: Double? = nil,
            better: MetricsBetter = .neither, history: [Double] = []
        ) {
            self.label = label
            self.value = value
            self.unit = unit
            self.decimals = decimals
            self.delta = delta
            self.better = better
            self.history = history
        }
    }

    /// The tiles, in the order they are shown.
    public var tiles: [Tile]
    /// What the deltas compare the figures with, such as main; nil when it goes without saying.
    public var baseline: String?

    public init(tiles: [Tile], baseline: String? = nil) {
        self.tiles = tiles
        self.baseline = baseline
    }
}

/// MetricsTone is what the delta of a figure means: its color, and the word VoiceOver says of it.
enum MetricsTone: Sendable, Hashable, CaseIterable {
    /// The figure went the way that is better.
    case good
    /// The figure went the way that is worse.
    case bad
    /// The figure did not move, or neither way is better.
    case neutral
}

extension MetricsCardContent.Tile {
    /// What the delta of the tile means, as its better way says.
    var tone: MetricsTone {
        guard let delta, delta != 0, delta.isFinite else { return .neutral }
        switch better {
        case .neither: return .neutral
        case .higher: return delta > 0 ? .good : .bad
        case .lower: return delta < 0 ? .good : .bad
        }
    }
}

#if os(macOS)
    extension ConversationLayouts {
        /// The body of a metrics card: its tiles side by side, as many in a row as the width holds
        /// with the widest figure whole, the rows balanced. Each tile writes its label in grey, its
        /// figure large with its unit in grey after it, then its delta: an arrow and the signed
        /// amount, with the change in percent when it means something, green when it is good news,
        /// red when it is bad, grey when neither, so the color never carries the meaning alone. Its
        /// history follows, a thin grey line, when every tile has one. VoiceOver reads a sentence per
        /// tile, which says the tone in words.
        public static func metricsBody(_ content: MetricsCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            var result = MetricsLayout(content, width: width, locale: locale).layout()
            result.accessibilityLabel = content.tiles.map { MetricsWords($0, locale: locale).spoken }
                .joined(separator: "\n")
            return result
        }

        /// The grey tag after the title of a metrics card, which says what its deltas compare the
        /// figures with; nil without a baseline.
        public static func metricsTag(_ content: MetricsCardContent, locale: Locale) -> String? {
            guard let baseline = content.baseline?.trimmingCharacters(in: .whitespacesAndNewlines),
                !baseline.isEmpty
            else { return nil }
            return LocalizedStringResource("compared with \(baseline)", table: "CardMetrics", bundle: #bundle)
                .string(in: locale)
        }
    }

    extension MetricsTone {
        /// The color of a delta of the tone: the green and the red of text, grey for neither.
        var color: NativeColor {
            switch self {
            case .good: .addition
            case .bad: .removal
            case .neutral: .textSecondary
            }
        }

        /// What VoiceOver says of a delta of the tone, after it; nil for neither.
        func spokenName(locale: Locale) -> String? {
            let name: LocalizedStringResource? =
                switch self {
                case .good: LocalizedStringResource("better", table: "CardMetrics", bundle: #bundle)
                case .bad: LocalizedStringResource("worse", table: "CardMetrics", bundle: #bundle)
                case .neutral: nil
                }
            return name?.string(in: locale)
        }
    }

    /// MetricsWords writes what a tile says in the language of its reader: its figure, its delta and
    /// the change in percent. The drawing and VoiceOver read the same words.
    struct MetricsWords {
        let tile: MetricsCardContent.Tile
        let locale: Locale

        /// The change under which the change in percent keeps one decimal: "2.2%", but "16%".
        private static let fineShare = 0.1

        init(_ tile: MetricsCardContent.Tile, locale: Locale) {
            self.tile = tile
            self.locale = locale
        }

        /// The unit of the tile, nil for none.
        var unit: String? {
            guard let unit = tile.unit?.trimmingCharacters(in: .whitespacesAndNewlines), !unit.isEmpty else {
                return nil
            }
            return unit
        }

        /// Whether the figure is a percentage, whose delta is written in points and has no change in
        /// percent.
        private var isPercentage: Bool { unit == "%" }

        /// The figure, with the digits of the reader: "1,284", "82,4" in French.
        var value: String {
            number(tile.value)
        }

        /// The figure and its unit, as VoiceOver says them: "48 s".
        var valueWithUnit: String {
            unit.map { "\(value) \($0)" } ?? value
        }

        /// The size of the delta and its unit, without a sign: "9 s", "1.3 pt"; nil without a delta.
        var amount: String? {
            guard let delta = tile.delta else { return nil }
            let size = number(abs(delta))
            if isPercentage {
                return LocalizedStringResource("\(size) pt", table: "CardMetrics", bundle: #bundle).string(in: locale)
            }
            return unit.map { "\(size) \($0)" } ?? size
        }

        /// The change since the baseline as a share of the figure then: -0.16 for a figure that lost
        /// 16 %. Nil without a delta, for a percentage, and for a figure that was not above zero,
        /// whose share would mean nothing; nil too for a change too small to write.
        var share: Double? {
            guard let delta = tile.delta, delta != 0, !isPercentage else { return nil }
            let before = tile.value - delta
            guard before > 0, tile.value >= 0 else { return nil }
            let share = delta / before
            guard share.isFinite, abs(share) >= 0.0005 else { return nil }
            return share
        }

        /// The size of the change in percent, without a sign: "16%", "2.2 %" in French.
        var percent: String? {
            guard let share else { return nil }
            let size = abs(share)
            let decimals = size < Self.fineShare ? 1 : 0
            return size.formatted(.percent.precision(.fractionLength(0...decimals)).locale(locale))
        }

        /// The line of the delta: an arrow and the signed amount, then the signed change in percent
        /// when there is one: "↓ −9 s · −16%". A delta of zero reads "→ ±0 s". Nil without a delta.
        var deltaLine: String? {
            guard let delta = tile.delta, let amount else { return nil }
            let (arrow, sign) =
                delta > 0 ? ("\u{2191}", "+") : delta < 0 ? ("\u{2193}", Format.minus) : ("\u{2192}", "\u{00B1}")
            let line = "\(arrow) \(sign)\(amount)"
            guard let percent else { return line }
            return "\(line) \u{00B7} \(sign)\(percent)"
        }

        /// What VoiceOver says of the tile: its label, its figure, which way it moved and by how
        /// much, the change in percent, and whether that is good news, as the color tells it.
        var spoken: String {
            var move: String?
            if let delta = tile.delta, let amount {
                let words: LocalizedStringResource =
                    delta > 0
                    ? LocalizedStringResource("up \(amount)", table: "CardMetrics", bundle: #bundle)
                    : delta < 0
                        ? LocalizedStringResource("down \(amount)", table: "CardMetrics", bundle: #bundle)
                        : LocalizedStringResource("unchanged", table: "CardMetrics", bundle: #bundle)
                move = words.string(in: locale)
            }
            return AccessibilityText.sentence([
                tile.label, valueWithUnit, move, percent, tile.tone.spokenName(locale: locale),
            ])
        }

        /// A number with the decimals of the tile and the digits of the reader.
        private func number(_ value: Double) -> String {
            value.formatted(.number.precision(.fractionLength(max(tile.decimals, 0))).locale(locale))
        }
    }

    /// MetricsLayout lays out the body of a metrics card: its tiles in rows of the same columns.
    private struct MetricsLayout {
        /// TileTexts are the texts of one tile, laid out at the width of a column.
        struct TileTexts {
            let label: TextBlock
            let figure: TextBlock
            let delta: TextBlock?
            let history: [Double]

            /// The width of its widest text.
            var width: CGFloat {
                max(label.size.width, figure.size.width, delta?.size.width ?? 0)
            }
        }

        let tiles: [MetricsCardContent.Tile]
        let width: CGFloat
        let locale: Locale
        /// How many tiles stand side by side.
        let columns: Int
        /// The gap between two columns.
        let gap: CGFloat
        /// Whether the tiles draw their histories: only when every one has a history, so a row never
        /// reads as missing one.
        let drawsHistories: Bool

        init(_ content: MetricsCardContent, width: CGFloat, locale: Locale) {
            tiles = content.tiles
            self.width = width
            self.locale = locale
            let gap = Spacing.l
            self.gap = gap
            drawsHistories = content.tiles.allSatisfy { $0.history.filter(\.isFinite).count >= 2 }
            // As many columns as keep the widest line of a tile whole, then as few as fill the same
            // rows, so the last row is never much shorter than the others.
            let widest = content.tiles.map { Self.naturalWidth($0, width: width, locale: locale) }.max() ?? 0
            var columns = max(content.tiles.count, 1)
            while columns > 1, (width - gap * CGFloat(columns - 1)) / CGFloat(columns) < widest {
                columns -= 1
            }
            let rows = (max(content.tiles.count, 1) + columns - 1) / columns
            self.columns = (max(content.tiles.count, 1) + rows - 1) / rows
        }

        /// The width of a column.
        private var columnWidth: CGFloat {
            max((width - gap * CGFloat(columns - 1)) / CGFloat(columns), 1)
        }

        func layout() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            let rows = stride(from: 0, to: tiles.count, by: columns).map {
                Array(tiles[$0..<min($0 + columns, tiles.count)])
            }
            for (index, row) in rows.enumerated() {
                if index > 0 { top += Spacing.m }
                let laid = self.row(row.map { Self.texts($0, width: columnWidth, locale: locale) }, top: top)
                result.items += laid.items
                top = laid.bottom
            }
            // A history ending low keeps some room above the bottom of the card.
            result.height = top + (drawsHistories ? Spacing.xs : 0)
            return result
        }

        /// The tiles of one row whose top is top, each in its column, their figures, their deltas and
        /// their histories on the same lines; and the bottom of the row.
        private func row(_ texts: [TileTexts], top: CGFloat) -> (items: [DrawItem], bottom: CGFloat) {
            let labels = texts.map(\.label.size.height).max() ?? 0
            let figureTop = top + labels + Spacing.xxxs
            let figures = texts.map(\.figure.size.height).max() ?? 0
            let deltaTop = figureTop + figures
            let deltas = texts.compactMap { $0.delta?.size.height }.max() ?? 0
            let historyTop = deltaTop + deltas + (deltas > 0 ? Spacing.xxs : Spacing.xxxs)
            // The histories of a row are as wide as its widest text, so each reads as part of its
            // tile, a clear gap from the next.
            let historyWidth = min(texts.map(\.width).max() ?? columnWidth, columnWidth)
            var items: [DrawItem] = []
            for (column, tile) in texts.enumerated() {
                let left = CGFloat(column) * (columnWidth + gap)
                items.append(.text(tile.label, origin: CGPoint(x: left, y: top), clip: nil))
                items.append(.text(tile.figure, origin: CGPoint(x: left, y: figureTop), clip: nil))
                if let delta = tile.delta {
                    items.append(.text(delta, origin: CGPoint(x: left, y: deltaTop), clip: nil))
                }
                if drawsHistories,
                    let line = history(
                        tile.history, frame: CGRect(x: left, y: historyTop, width: historyWidth, height: Spacing.l))
                {
                    items.append(line)
                }
            }
            let bottom = drawsHistories ? historyTop + Spacing.l : deltaTop + deltas
            return (items, bottom)
        }

        /// The thin grey line of a history within frame, its lowest value at the bottom and its
        /// highest at the top, a flat one through the middle, as one whose range is too wide for a
        /// double; nil for fewer than two values.
        private func history(_ values: [Double], frame: CGRect) -> DrawItem? {
            let values = values.filter(\.isFinite)
            guard values.count >= 2, let low = values.min(), let high = values.max() else { return nil }
            let span = high - low
            let line = Spacing.hairline
            // The line keeps its whole width inside the frame.
            let box = frame.insetBy(dx: line / 2, dy: line / 2)
            let step = box.width / CGFloat(values.count - 1)
            let path = CGMutablePath()
            for (index, value) in values.enumerated() {
                let ratio = span.isFinite && span > 0 ? CGFloat(min(max((value - low) / span, 0), 1)) : 0.5
                let point = CGPoint(x: box.minX + step * CGFloat(index), y: box.maxY - ratio * box.height)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            return .stroke(RowPath(path), color: .textSecondary, width: line, dash: [])
        }

        /// The widest line of a tile, its label on one line: the least a column holds without cutting
        /// it.
        private static func naturalWidth(_ tile: MetricsCardContent.Tile, width: CGFloat, locale: Locale) -> CGFloat {
            texts(tile, width: width, locale: locale).width
        }

        /// The texts of a tile within width: its grey label on two lines at most, its figure large
        /// with its grey unit, and its delta in the color of its tone, each line cut at its end.
        private static func texts(_ tile: MetricsCardContent.Tile, width: CGFloat, locale: Locale) -> TileTexts {
            let words = MetricsWords(tile, locale: locale)
            let label = TextBlock(
                NativeText.label(tile.label, style: .subtitle, color: .textSecondary), width: width, maximumLines: 2,
                lineBreak: .byTruncatingTail)
            let figure = NSMutableAttributedString(
                attributedString: NativeText.label(words.value, style: .sectionTitle))
            if let unit = words.unit {
                figure.append(NativeText.label(" \(unit)", style: .text, color: .textSecondary))
            }
            let delta = words.deltaLine.map { line in
                TextBlock(
                    NativeText.label(line, style: .subtitle, color: tile.tone.color), width: width, maximumLines: 1,
                    lineBreak: .byTruncatingTail)
            }
            return TileTexts(
                label: label,
                figure: TextBlock(figure, width: width, maximumLines: 1, lineBreak: .byTruncatingTail),
                delta: delta, history: tile.history)
        }
    }
#endif
