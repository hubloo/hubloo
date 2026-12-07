import AppKit
import Testing

@testable import DesignSystem

/// The colors of the series of a chart: four, in a fixed order, each seen on the grey of a card.
@Suite struct CardChartColorTests {
    private let colors: [NativeColor] = [.chartSeries1, .chartSeries2, .chartSeries3, .chartSeries4]

    @Test(arguments: [false, true])
    func theSeriesOfAChartAreSeenOnTheCard(dark: Bool) {
        let palette = Palette.standard
        let card = dark ? palette.surfaceSecondary.dark : palette.surfaceSecondary.light
        let swatches = colors.map { $0.swatch(in: palette) }
        #expect(
            swatches == [palette.chartSeries1, palette.chartSeries2, palette.chartSeries3, palette.chartSeries4])
        for (index, swatch) in swatches.enumerated() {
            let color = dark ? swatch.dark : swatch.light
            #expect(color.opacity == 1)
            let contrast = color.contrast(with: card)
            #expect(contrast >= 3, "series \(index + 1) \(dark ? "dark" : "light"): \(contrast)")
        }
        #expect(Set(swatches.map { dark ? $0.dark : $0.light }.map { "\($0)" }).count == 4)
    }
}

/// The axis of a chart: round ticks around its values, and one tick for values no rounding holds.
@Suite struct CardChartScaleTests {
    private let plot = CGRect(x: 0, y: 10, width: 100, height: 100)

    @Test func theScaleHoldsEveryValueBetweenRoundTicks() {
        let line = ChartScale([333, 421], fromZero: false)
        #expect(line.ticks == [325, 350, 375, 400, 425])
        let bars = ChartScale([3, -1, 4], fromZero: true)
        #expect(bars.ticks.first ?? 0 <= -1 && bars.ticks.last ?? 0 >= 4 && bars.ticks.contains(0))
        let flat = ChartScale([5, 5, 5], fromZero: false)
        #expect(flat.low < 5 && flat.high > 5, "a flat series has an axis around it")
        let nothing = ChartScale([0, 0], fromZero: true)
        #expect(nothing.low == 0 && nothing.high == 1)
        let fraction = ChartScale([0, 1], fromZero: true)
        #expect(fraction.ticks == [0, 0.25, 0.5, 0.75, 1] && fraction.fractionDigits == 2)
        #expect(line.y(325, in: plot) == plot.maxY && line.y(425, in: plot) == plot.minY)
    }

    @Test func anAxisPastTheRangeOfANumberHasOneTickAndHoldsItsValues() {
        let extremes = ChartScale([1e308, -1e308], fromZero: false)
        #expect(extremes.ticks == [-1e308], "one tick, under the values")
        #expect(extremes.y(-1e308, in: plot) == plot.maxY && extremes.y(1e308, in: plot) == plot.minY)
        #expect(extremes.y(0, in: plot) == plot.midY)
        let bars = ChartScale([1.7e308, 1e308], fromZero: true)
        #expect(bars.ticks == [0] && bars.y(0, in: plot) == plot.maxY && bars.y(1.7e308, in: plot) == plot.minY)
        let flat = ChartScale([1.7e308, 1.7e308], fromZero: false)
        #expect(flat.ticks == [1.7e308] && flat.y(1.7e308, in: plot) == plot.midY, "a flat axis without height")
    }

    @Test(arguments: [
        ChartCardContent(kind: .line, labels: ["a", "b"], series: [.init(values: [1e308, -1e308])]),
        ChartCardContent(kind: .bar, labels: ["a", "b"], series: [.init(values: [1e308, -1e308])]),
        ChartCardContent(kind: .line, labels: ["a", "b", "c"], series: [.init(values: [-1e308, -1e308, -1e308])]),
        ChartCardContent(kind: .bar, labels: ["a"], series: [.init(values: [1e308])]),
        ChartCardContent(kind: .line, labels: ["a"], series: [.init(values: [1e308])]),
        ChartCardContent(kind: .line, labels: ["a", "b"], series: [.init(values: [7, 7])], unit: "ms"),
        ChartCardContent(kind: .bar, labels: ["a"], series: [.init(values: [7])], unit: "ms"),
    ])
    func anyChartDrawsWithinFiniteFrames(_ content: ChartCardContent) {
        let layout = ConversationLayouts.chartBody(content, width: 466, locale: Locale(identifier: "en"))

        #expect(layout.height.isFinite && layout.height > 0)
        #expect(layout.hits.count == content.labels.count)
        #expect(layout.hits.allSatisfy { !$0.frame.isNull && $0.frame.width.isFinite && $0.frame.height > 0 })
        let frames = layout.items.map(\.frame).filter { !$0.isNull }
        #expect(frames.allSatisfy { [$0.minX, $0.minY, $0.maxX, $0.maxY].allSatisfy(\.isFinite) })
        #expect(!layout.texts.isEmpty, "at least its tick")
    }
}

/// The body of the chart card: one axis, the lines or the bars of its series in their colors, the
/// labels under it, the legend, a hit per point, and what VoiceOver says of it.
@Suite struct CardChartTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    /// The non-breaking space between a value and its unit.
    private let space = "\u{00A0}"

    /// The cold start of a branch against main, over four commits.
    private let coldStart = ChartCardContent(
        kind: .line, labels: ["a41", "a42", "a43", "a44"],
        series: [
            .init(name: "main", values: [412, 416, 409, 421]), .init(name: "branch", values: [405, 371, 352, 333]),
        ], unit: "ms")

    /// The size of three bundles before and after a change, one shrunk to nothing, one grown.
    private let bundles = ChartCardContent(
        kind: .bar, labels: ["app", "kit", "runner"],
        series: [.init(name: "Before", values: [4, 2, 3]), .init(name: "After", values: [3, 0, -1])], unit: "MB")

    private let series: [NativeColor] = [.chartSeries1, .chartSeries2, .chartSeries3, .chartSeries4]

    /// A stroke a layout draws.
    private struct Stroke {
        let frame: CGRect
        let color: NativeColor
        let isDashed: Bool
    }

    /// The strokes of a layout: the lines, and the dashed line of a pinned point.
    private func strokes(_ layout: RowLayout) -> [Stroke] {
        layout.items.compactMap { item in
            if case .stroke(_, let color, _, let dash) = item {
                Stroke(frame: item.frame, color: color, isDashed: !dash.isEmpty)
            } else {
                nil
            }
        }
    }

    /// The fills of a layout in one of colors.
    private func fills(_ layout: RowLayout, _ colors: [NativeColor]) -> [(frame: CGRect, color: NativeColor)] {
        layout.items.compactMap { item in
            if case .fill(let frame, _, let color) = item, colors.contains(color) { (frame, color) } else { nil }
        }
    }

    private func strings(_ layout: RowLayout) -> [String] {
        layout.texts.map(\.block.text.string)
    }

    private func text(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    @Test func aLineChartDrawsEachSeriesInItsColorNamedAtItsEnd() throws {
        let layout = ConversationLayouts.chartBody(coldStart, width: width, locale: english)

        let lines = strokes(layout)
        #expect(lines.map(\.color) == [.chartSeries1, .chartSeries2], "the colors in their fixed order")
        #expect(lines.allSatisfy { !$0.isDashed }, "no point is pinned")
        let main = try text("main", in: layout)
        let branch = try text("branch", in: layout)
        let end = lines.map(\.frame.maxX).max() ?? 0
        #expect(main.origin.x > end && branch.origin.x > end, "each line is named after its end")
        #expect(main.origin.y + main.block.size.height <= branch.origin.y, "main ends above branch")
        // The last point is shown: its dots, ringed, and its values in the legend.
        #expect(fills(layout, series).count == 2 + 2, "a dot per line, a swatch per series")
        #expect(fills(layout, [.surfaceSecondary]).count == 2, "each dot ringed with the grey of the card")
        let legend = strings(layout).suffix(3)
        #expect(Array(legend) == ["a44", "main 421\(space)ms", "branch 333\(space)ms"])
        #expect(layout.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width + 0.5 }, "within its width")
        #expect(layout.height >= (layout.texts.map { $0.origin.y + $0.block.size.height }.max() ?? 0))
    }

    @Test func theAxisHasRoundTicksWrittenWithTheUnit() throws {
        let layout = ConversationLayouts.chartBody(coldStart, width: width, locale: english)

        // From 333 to 421: steps of 25, from 325 to 425.
        let ticks = ["325", "350", "375", "400", "425"].map { "\($0)\(space)ms" }
        let drawn = try ticks.map { try text($0, in: layout) }
        #expect(Set(drawn.map { $0.origin.x + $0.block.size.width }).count == 1, "right-aligned in one column")
        #expect(drawn.map(\.origin.y) == drawn.map(\.origin.y).sorted(by: >), "from the bottom up")
        let grid = fills(layout, [.fill])
        #expect(grid.count == ticks.count, "a faint line across the plot at each tick")
        for (tick, line) in zip(drawn, grid) {
            #expect(abs(tick.origin.y + tick.block.size.height / 2 - line.frame.midY) < 0.5)
            #expect(line.frame.minX > tick.origin.x + tick.block.size.width)
        }

        let percent = ChartCardContent(
            kind: .bar, labels: ["a", "b"], series: [.init(values: [12, 38])], unit: "%")
        let inEnglish = strings(ConversationLayouts.chartBody(percent, width: width, locale: english))
        let inFrench = strings(ConversationLayouts.chartBody(percent, width: width, locale: french))
        #expect(inEnglish.contains("40%") && inEnglish.contains("0%"), "a percent as the reader writes it")
        #expect(inFrench.contains(0.4.formatted(.percent.locale(french))))

        let large = ChartCardContent(kind: .bar, labels: ["a", "b"], series: [.init(values: [12_000, 48_000])])
        #expect(strings(ConversationLayouts.chartBody(large, width: width, locale: english)).contains("60K"))
        let small = ChartCardContent(kind: .bar, labels: ["a", "b"], series: [.init(values: [0.4, 1])])
        #expect(strings(ConversationLayouts.chartBody(small, width: width, locale: english)).contains("0.25"))
    }

    @Test func aBarChartDrawsItsBarsFromZero() throws {
        let layout = ConversationLayouts.chartBody(bundles, width: width, locale: english)

        let bars = fills(layout, series).filter { $0.frame.height > Size.dot }
        #expect(bars.map(\.color) == [.chartSeries1, .chartSeries2, .chartSeries1, .chartSeries1, .chartSeries2])
        let base = try #require(fills(layout, [.strongFill]).first, "the zero line stands out of the grid")
        let zero = base.frame.midY
        let rising = bars.filter { $0.frame.minY < zero - 1 }
        let falling = bars.filter { $0.frame.minY >= zero - 1 }
        #expect(rising.count == 4 && falling.count == 1, "nothing for zero, below the line for -1")
        #expect(rising.allSatisfy { abs($0.frame.maxY - zero) < 0.5 })
        #expect(falling.allSatisfy { abs($0.frame.minY - zero) < 0.5 })
        #expect(strokes(layout).isEmpty, "no line, and no name at an end")
        // Unpinned, the legend names the series alone.
        let legend = strings(layout).filter { ["Before", "After"].contains($0) }
        #expect(legend == ["Before", "After"])
        #expect(fills(layout, series).filter { $0.frame.height <= Size.dot }.count == 2, "a swatch per series")
        #expect(fills(layout, [.hoverFill]).isEmpty)
    }

    @Test func eachPointIsAHitThatSaysItsValues() {
        let layout = ConversationLayouts.chartBody(coldStart, width: width, locale: english)

        #expect(layout.hits.map(\.action) == (0..<4).map { .command(ConversationLayouts.chartPointCommand($0)) })
        #expect(layout.hits[1].label == "a42, main 416\(space)ms, branch 371\(space)ms")
        #expect(layout.hits[1].help == "a42\nmain 416\(space)ms\nbranch 371\(space)ms")
        #expect(layout.hits.allSatisfy { $0.hoverFill == .hoverFill })
        for (hit, next) in zip(layout.hits, layout.hits.dropFirst()) {
            #expect(abs(hit.frame.maxX - next.frame.minX) < 0.5, "side by side across the plot")
            #expect(hit.frame.minY == next.frame.minY && hit.frame.height == next.frame.height)
        }
        let lines = strokes(layout).map(\.frame)
        #expect(layout.hits.first?.frame.minX ?? 0 <= lines.map(\.minX).min() ?? 0)
        #expect(layout.hits.last?.frame.maxX ?? 0 >= lines.map(\.maxX).max() ?? 0)

        #expect(ConversationLayouts.chartPoint(of: ConversationLayouts.chartPointCommand(3)) == 3)
        #expect(ConversationLayouts.chartPoint(of: CardCommand.open) == nil)
        #expect(ConversationLayouts.chartPoint(of: "card/chart/point/x") == nil)

        let single = ChartCardContent(
            kind: .line, labels: ["Mon", "Tue"], series: [.init(values: [1.9, 1.25])], unit: "s")
        let hit = ConversationLayouts.chartBody(single, width: width, locale: french).hits[1]
        #expect(hit.label == "Tue, 1,25\(space)s", "an unnamed series says its value alone")
    }

    @Test func aPinnedPointIsMarkedAndItsValuesSaidInTheLegend() {
        let pinned = ConversationLayouts.chartBody(coldStart, width: width, locale: english, pinned: 1)

        let dashed = strokes(pinned).filter(\.isDashed)
        #expect(dashed.count == 1)
        #expect(dashed.first?.color == .textSecondary)
        let hit = pinned.hits[1].frame
        #expect(dashed.first.map { $0.frame.midX > hit.minX && $0.frame.midX < hit.maxX } == true, "through the point")
        #expect(Array(strings(pinned).suffix(3)) == ["a42", "main 416\(space)ms", "branch 371\(space)ms"])

        let outside = ConversationLayouts.chartBody(coldStart, width: width, locale: english, pinned: 9)
        #expect(strokes(outside).filter(\.isDashed).isEmpty, "a point the chart does not have is not pinned")

        let bars = ConversationLayouts.chartBody(bundles, width: width, locale: english, pinned: 2)
        let column = fills(bars, [.hoverFill])
        #expect(column.count == 1, "a faint column behind the bars of the point")
        #expect(Array(strings(bars).suffix(3)) == ["runner", "Before 3\(space)MB", "After -1\(space)MB"])

        let alone = ChartCardContent(kind: .bar, labels: ["a", "b"], series: [.init(values: [1, 2])])
        let unpinned = ConversationLayouts.chartBody(alone, width: width, locale: english)
        let pinnedAlone = ConversationLayouts.chartBody(alone, width: width, locale: english, pinned: 1)
        #expect(
            strings(pinnedAlone).count == strings(unpinned).count + 2,
            "one series without a point pinned has no legend")
        #expect(Array(strings(pinnedAlone).suffix(2)) == ["b", "2"])
        #expect(fills(pinnedAlone, series).count == 2, "the bars alone: no swatch for one series")
    }

    @Test func crowdedLabelsAreThinnedAndTheLastKept() {
        let days = (1...60).map { "Dec \($0)" }
        let content = ChartCardContent(
            kind: .line, labels: days, series: [.init(values: days.indices.map { Double($0 % 7) })])

        let layout = ConversationLayouts.chartBody(content, width: width, locale: english)

        // The labels under the plot, above the legend, which names the newest point too.
        let named = layout.texts.filter { days.contains($0.block.text.string) }
        let row = named.map(\.origin.y).min()
        let labels = named.filter { $0.origin.y == row }.sorted { $0.origin.x < $1.origin.x }
        #expect(labels.count > 2 && labels.count < 30)
        #expect(labels.first?.block.text.string == "Dec 1")
        #expect(labels.contains { $0.block.text.string == "Dec 60" }, "the newest point keeps its label")
        for (label, next) in zip(labels, labels.dropFirst()) {
            #expect(label.origin.x + label.block.size.width < next.origin.x, "no two labels overlap")
        }
        #expect(layout.hits.count == 60)
    }

    @Test func theNamesOfLinesEndingTogetherDoNotOverlap() {
        let content = ChartCardContent(
            kind: .line, labels: ["a", "b"],
            series: [
                .init(name: "p50", values: [1, 10]), .init(name: "p95", values: [2, 10]),
                .init(name: "p99", values: [3, 10]),
            ])

        let layout = ConversationLayouts.chartBody(content, width: width, locale: english)

        let names = ["p50", "p95", "p99"].compactMap { name in layout.texts.first { $0.block.text.string == name } }
        #expect(names.count == 3)
        let frames = names.map { CGRect(origin: $0.origin, size: $0.block.size) }
        for (index, frame) in frames.enumerated() {
            for other in frames[(index + 1)...] { #expect(!frame.intersects(other)) }
            #expect(frame.minY >= 0)
        }
        #expect(strokes(layout).map(\.color) == [.chartSeries1, .chartSeries2, .chartSeries3])
    }

    @Test func aChartSaysWhatItIsAndWhereEachSeriesGoes() {
        let inEnglish = ConversationLayouts.chartBody(coldStart, width: width, locale: english).spokenText
        let inFrench = ConversationLayouts.chartBody(coldStart, width: width, locale: french).spokenText

        #expect(
            inEnglish.components(separatedBy: "\n") == [
                "Line chart, 2 series, 4 points",
                "main, from 412\(space)ms to 421\(space)ms, lowest 409\(space)ms (a43), highest 421\(space)ms (a44)",
                "branch, from 405\(space)ms to 333\(space)ms, lowest 333\(space)ms (a44), highest 405\(space)ms (a41)",
            ])
        #expect(
            inFrench.components(separatedBy: "\n") == [
                "Graphique en courbes, 2 séries, 4 points",
                "main, de 412\(space)ms à 421\(space)ms, "
                    + "au plus bas 409\(space)ms (a43), au plus haut 421\(space)ms (a44)",
                "branch, de 405\(space)ms à 333\(space)ms, "
                    + "au plus bas 333\(space)ms (a44), au plus haut 405\(space)ms (a41)",
            ])

        let one = ChartCardContent(kind: .bar, labels: ["app"], series: [.init(values: [4])], unit: "MB")
        #expect(
            ConversationLayouts.chartBody(one, width: width, locale: english).spokenText
                == "Bar chart, 1 series, 1 point\nlowest 4\(space)MB (app), highest 4\(space)MB (app)")
        #expect(
            ConversationLayouts.chartBody(one, width: width, locale: french).spokenText
                == "Graphique en barres, 1 série, 1 point\n"
                + "au plus bas 4\(space)MB (app), au plus haut 4\(space)MB (app)")

        // The card reads it after its heading.
        let card = ConversationLayouts.card(
            header: CardHeader(symbol: .chart, title: "Cold start"), state: .shown, isOpen: false, isSending: false,
            buttons: [], actions: [], width: width, locale: english
        ) { ConversationLayouts.chartBody(coldStart, width: $0, locale: english) }
        #expect(card.spokenText.hasPrefix("Cold start") && card.spokenText.hasSuffix("\n" + inEnglish))
    }

    @Test func aChartKeepsFourSeriesThatHoldAValuePerLabel() {
        let content = ChartCardContent(
            kind: .line, labels: ["a", "b"],
            series: [
                .init(name: "1", values: [1, 2]), .init(name: "short", values: [1]),
                .init(name: "2", values: [1, .nan]), .init(name: "3", values: [3, 4]),
                .init(name: "4", values: [5, 6]),
                .init(name: "5", values: [7, 8]), .init(name: "6", values: [9, 10]),
            ], unit: " ms ")

        #expect(content.series.map(\.name) == ["1", "3", "4", "5"], "never a fifth color")
        #expect(content.unit == "ms")
        #expect(ChartCardContent(kind: .line, labels: [], series: [.init(values: [])]).isEmpty)
        #expect(ChartCardContent(kind: .bar, labels: ["a"], series: [.init(values: [.infinity])]).isEmpty)
        let empty = ChartCardContent(kind: .line, labels: ["a"], series: [])
        #expect(ConversationLayouts.chartBody(empty, width: width, locale: english).height == 0)
        let point = ChartCardContent(kind: .line, labels: ["a"], series: [.init(values: [1])])
        let laid = ConversationLayouts.chartBody(point, width: width, locale: english)
        #expect(strokes(laid).isEmpty && fills(laid, series).count == 1, "one point is a dot")
    }
}
