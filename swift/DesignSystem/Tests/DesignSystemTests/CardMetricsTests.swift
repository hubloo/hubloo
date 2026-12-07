import AppKit
import Testing

@testable import DesignSystem

/// The body of the metrics card: its tiles side by side, the delta of each with an arrow and a sign
/// in the color of its tone, its history as a grey line, and what VoiceOver says of it.
@Suite struct CardMetricsTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")

    private typealias Tile = MetricsCardContent.Tile

    /// The figures of a build after an optimization, compared with main.
    private let build = MetricsCardContent(
        tiles: [
            Tile(
                label: "Build time", value: 48, unit: "s", delta: -9, better: .lower, history: [61, 59, 60, 57, 48]),
            Tile(label: "Tests", value: 1284, delta: 12, better: .higher, history: [1248, 1263, 1284]),
            Tile(
                label: "Coverage", value: 82.4, unit: "%", decimals: 1, delta: 1.3, better: .higher,
                history: [80.1, 81.1, 82.4]),
            Tile(
                label: "Binary size", value: 14.2, unit: "MB", decimals: 1, delta: 0.3, better: .lower,
                history: [13.9, 14.2]),
        ], baseline: "main")

    private func text(_ string: String, in layout: RowLayout) throws -> (block: TextBlock, origin: CGPoint) {
        try #require(layout.texts.first { $0.block.text.string == string })
    }

    private func color(of text: (block: TextBlock, origin: CGPoint)) -> NSColor? {
        text.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    /// The strokes a layout draws, from the left.
    private func strokes(_ layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .stroke = item { item.frame } else { nil }
        }.sorted { $0.minX < $1.minX }
    }

    /// The tiles of a layout, as the left edges of their labels from the top, row by row.
    private func rows(_ layout: RowLayout, labels: [String]) throws -> [[CGFloat]] {
        let origins = try labels.map { try text($0, in: layout).origin }
        let tops = Set(origins.map(\.y)).sorted()
        return tops.map { top in origins.filter { $0.y == top }.map(\.x).sorted() }
    }

    @Test func aTileWritesItsLabelItsFigureAndItsDeltaOneUnderTheOther() throws {
        let layout = ConversationLayouts.metricsBody(build, width: width, locale: english)

        let label = try text("Build time", in: layout)
        let figure = try text("48 s", in: layout)
        let delta = try text("\u{2193} \u{2212}9 s \u{00B7} \u{2212}16%", in: layout)
        #expect(label.origin.x == 0 && figure.origin.x == 0 && delta.origin.x == 0)
        #expect(figure.origin.y >= label.origin.y + label.block.size.height)
        #expect(delta.origin.y >= figure.origin.y + figure.block.size.height)
        #expect(color(of: label) == NativeColor.textSecondary.nsColor, "the label is grey")
        #expect(color(of: figure) == NativeColor.textPrimary.nsColor, "the figure keeps the color of the text")
        let unit = figure.block.text.attribute(.foregroundColor, at: figure.block.length - 1, effectiveRange: nil)
        #expect(unit as? NSColor == NativeColor.textSecondary.nsColor, "the unit is grey")
        let figureFont = figure.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let labelFont = label.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect((figureFont?.pointSize ?? 0) > (labelFont?.pointSize ?? 0), "the figure stands out")
        #expect(layout.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width }, "within its width")
        #expect(layout.height >= (layout.items.map(\.frame.maxY).max() ?? 0))
        #expect(layout.hits.isEmpty, "a metrics card asks nothing")
    }

    @Test func aDeltaTakesTheColorOfItsToneWithAnArrowAndASign() throws {
        let content = MetricsCardContent(tiles: [
            Tile(label: "Build time", value: 48, unit: "s", delta: -9, better: .lower),
            Tile(label: "Binary size", value: 14.2, unit: "MB", decimals: 1, delta: 0.3, better: .lower),
            Tile(label: "Files", value: 12, delta: 3),
            Tile(label: "Warnings", value: 4, delta: 0, better: .lower),
        ])

        let layout = ConversationLayouts.metricsBody(content, width: width, locale: english)

        let good = try text("\u{2193} \u{2212}9 s \u{00B7} \u{2212}16%", in: layout)
        let bad = try text("\u{2191} +0.3 MB \u{00B7} +2.2%", in: layout)
        let neither = try text("\u{2191} +3 \u{00B7} +33%", in: layout)
        let flat = try text("\u{2192} \u{00B1}0", in: layout)
        #expect(color(of: good) == NativeColor.addition.nsColor)
        #expect(color(of: bad) == NativeColor.removal.nsColor)
        #expect(color(of: neither) == NativeColor.textSecondary.nsColor, "no way is better")
        #expect(color(of: flat) == NativeColor.textSecondary.nsColor, "nothing moved")
        #expect(
            content.tiles.map(\.tone) == [.good, .bad, .neutral, .neutral]
                && Tile(label: "Up", value: 1, delta: 1, better: .higher).tone == .good
                && Tile(label: "Down", value: 1, delta: -1, better: .higher).tone == .bad
                && Tile(label: "None", value: 1, better: .higher).tone == .neutral)
    }

    @Test func aDeltaIsWrittenInTheUnitOfItsFigure() {
        func line(_ tile: Tile, _ locale: Locale = Locale(identifier: "en")) -> String? {
            MetricsWords(tile, locale: locale).deltaLine
        }

        #expect(line(Tile(label: "Coverage", value: 82.4, unit: "%", decimals: 1, delta: 1.3)) == "\u{2191} +1.3 pt")
        #expect(line(Tile(label: "Tests", value: 1284, delta: 12)) == "\u{2191} +12 \u{00B7} +0.9%")
        #expect(line(Tile(label: "Size", value: 14.2, unit: "MB", decimals: 2, delta: -0.25)) != nil)
        #expect(line(Tile(label: "Tests", value: 1284)) == nil, "nothing without a delta")
        #expect(
            line(Tile(label: "Balance", value: -5, unit: "pt", delta: -10)) == "\u{2193} \u{2212}10 pt",
            "no share of a figure below zero")
        #expect(line(Tile(label: "Errors", value: 3, delta: 3)) == "\u{2191} +3", "no share of a figure that was zero")
        #expect(
            line(Tile(label: "Requests", value: 100_001, delta: 1)) == "\u{2191} +1", "no share too small to write")
        #expect(MetricsWords(Tile(label: "Tests", value: 1284), locale: english).value == "1,284")
        #expect(MetricsWords(Tile(label: "Ratio", value: 82.40, decimals: 2), locale: english).value == "82.40")

        let inFrench = line(Tile(label: "Size", value: 14.2, unit: "Mo", decimals: 1, delta: 0.3), french)
        #expect(inFrench?.hasPrefix("\u{2191} +0,3 Mo \u{00B7} +2,2") == true, "the digits of the reader")
        let points = line(Tile(label: "Coverage", value: 82.4, unit: "%", decimals: 1, delta: -1.3), french)
        #expect(points == "\u{2193} \u{2212}1,3 pt")
        #expect(MetricsWords(Tile(label: "Tests", value: 1284), locale: french).value.filter(\.isNumber) == "1284")
    }

    @Test func theTilesStandSideBySideAsTheWidthAllows() throws {
        let labels = build.tiles.map(\.label)

        let wide = ConversationLayouts.metricsBody(build, width: width, locale: english)
        let narrow = ConversationLayouts.metricsBody(build, width: 300, locale: english)
        let narrowest = ConversationLayouts.metricsBody(build, width: 120, locale: english)

        #expect(try rows(wide, labels: labels).count == 1, "four short tiles stand in one row")
        #expect(try rows(narrow, labels: labels).map(\.count) == [2, 2], "the rows are balanced, never 3 and 1")
        #expect(try rows(narrowest, labels: labels).map(\.count) == [1, 1, 1, 1])
        // The figures of a row stand on one line, and the columns line up from row to row.
        let tops = try ["48 s", "1,284"].map { try text($0, in: narrow).origin }
        #expect(tops[0].y == tops[1].y)
        let lefts = try rows(narrow, labels: labels)
        #expect(lefts[0] == lefts[1])

        let five = MetricsCardContent(tiles: (1...5).map { Tile(label: "Figure number \($0)", value: Double($0)) })
        let fiveLabels = five.tiles.map(\.label)
        #expect(
            try rows(ConversationLayouts.metricsBody(five, width: 380, locale: english), labels: fiveLabels)
                .map(\.count) == [3, 2])
    }

    @Test func aHistoryIsAGreyLineUnderItsTile() throws {
        let layout = ConversationLayouts.metricsBody(build, width: width, locale: english)

        let lines = strokes(layout)
        #expect(lines.count == 4, "one under every tile")
        let delta = try text("\u{2193} \u{2212}9 s \u{00B7} \u{2212}16%", in: layout)
        #expect(lines[0].minY >= delta.origin.y + delta.block.size.height, "under the delta")
        #expect(lines[0].minX == delta.origin.x, "in the column of its tile")
        let colors = layout.items.compactMap { item -> NativeColor? in
            if case .stroke(_, let color, _, _) = item { color } else { nil }
        }
        #expect(colors == Array(repeating: .textSecondary, count: 4))
        #expect(layout.height >= lines.map(\.maxY).max().map { $0 + Spacing.xs } ?? .infinity, "room under the line")

        // A flat history is a level line.
        let flat = MetricsCardContent(tiles: [
            Tile(label: "Flat", value: 3, history: [3, 3, 3]), Tile(label: "Steady", value: 3, history: [3, 3]),
        ])
        let level = strokes(ConversationLayouts.metricsBody(flat, width: width, locale: english))
        #expect(level.count == 2)
        #expect(level.allSatisfy { $0.height <= Spacing.hairline + 0.01 })

        // A tile without a history, or with one value, leaves every tile without its line.
        var some = build
        some.tiles[3].history = []
        let none = ConversationLayouts.metricsBody(some, width: width, locale: english)
        #expect(strokes(none).isEmpty)
        #expect(none.height < layout.height)
        some.tiles[3].history = [14.2]
        #expect(strokes(ConversationLayouts.metricsBody(some, width: width, locale: english)).isEmpty)
    }

    @Test func aFigurePastWhatADoubleScalesDrawsWithoutTrapping() throws {
        let content = MetricsCardContent(tiles: [
            Tile(label: "Huge", value: 1e308, delta: -1e308, better: .lower, history: [-1e308, 1e308, 0]),
            Tile(label: "Wild", value: .infinity, delta: .nan, better: .higher, history: [1e308, -1e308]),
            Tile(label: "From zero", value: 3, delta: 3, better: .higher, history: [0, 3]),
        ])

        let layout = ConversationLayouts.metricsBody(content, width: width, locale: english)

        let lines = strokes(layout)
        #expect(lines.count == 3)
        #expect(lines.allSatisfy { $0.minY.isFinite && $0.maxY.isFinite && $0.width.isFinite })
        #expect(lines.filter { $0.height <= Spacing.hairline + 0.01 }.count == 2, "a range past a double is level")
        #expect(content.tiles.map(\.tone) == [.good, .neutral, .good], "a delta that is not a number has no tone")
        let words = content.tiles.map { MetricsWords($0, locale: english) }
        #expect(words.map(\.share) == [nil, nil, nil], "no share of a figure that was zero or past a double")
        #expect(words[2].deltaLine == "\u{2191} +3")
        #expect(!layout.spokenText.isEmpty)
    }

    @Test func theTagSaysWhatTheDeltasCompareWith() {
        #expect(ConversationLayouts.metricsTag(build, locale: english) == "compared with main")
        #expect(ConversationLayouts.metricsTag(build, locale: french) == "compar\u{00E9} \u{00E0} main")
        #expect(ConversationLayouts.metricsTag(MetricsCardContent(tiles: build.tiles), locale: english) == nil)
        #expect(
            ConversationLayouts.metricsTag(MetricsCardContent(tiles: build.tiles, baseline: "  "), locale: english)
                == nil)
    }

    @Test func aMetricsCardSaysTheToneOfEachDelta() {
        let content = MetricsCardContent(
            tiles: [
                Tile(label: "Build time", value: 48, unit: "s", delta: -9, better: .lower),
                Tile(label: "Binary size", value: 14.2, unit: "MB", decimals: 1, delta: 0.3, better: .lower),
                Tile(label: "Coverage", value: 82.4, unit: "%", decimals: 1, delta: 1.3, better: .higher),
                Tile(label: "Warnings", value: 4, delta: 0, better: .lower),
                Tile(label: "Tests", value: 1284),
            ], baseline: "main")

        let inEnglish = ConversationLayouts.metricsBody(content, width: width, locale: english).spokenText
        let inFrench = ConversationLayouts.metricsBody(content, width: width, locale: french).spokenText

        #expect(
            inEnglish.components(separatedBy: "\n") == [
                "Build time, 48 s, down 9 s, 16%, better",
                "Binary size, 14.2 MB, up 0.3 MB, 2.2%, worse",
                "Coverage, 82.4 %, up 1.3 pt, better",
                "Warnings, 4, unchanged",
                "Tests, 1,284",
            ])
        let percent = { (share: Double, decimals: Int) in
            share.formatted(.percent.precision(.fractionLength(0...decimals)).locale(french))
        }
        #expect(
            inFrench.components(separatedBy: "\n") == [
                "Build time, 48 s, en baisse de 9 s, \(percent(9.0 / 57, 0)), mieux",
                "Binary size, 14,2 MB, en hausse de 0,3 MB, \(percent(0.3 / 13.9, 1)), moins bien",
                "Coverage, 82,4 %, en hausse de 1,3 pt, mieux",
                "Warnings, 4, inchang\u{00E9}",
                "Tests, \(MetricsWords(content.tiles[4], locale: french).value)",
            ])
        let tones = MetricsTone.allCases.map { $0.spokenName(locale: english) }
        #expect(tones == ["better", "worse", nil], "nothing said of a delta of no tone")
        // The card reads it after its heading and the tag that says what the deltas compare with.
        let card = ConversationLayouts.card(
            header: CardHeader(
                symbol: .metrics, title: "Benchmark", tag: ConversationLayouts.metricsTag(content, locale: english)),
            state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width,
            locale: english
        ) { ConversationLayouts.metricsBody(content, width: $0, locale: english) }
        #expect(card.spokenText == "Benchmark, compared with main\n" + inEnglish)
    }
}
