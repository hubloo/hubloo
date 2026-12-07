import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The chart card: its series mapped onto the chart of the design system, and the point a click
/// pins.
extension CardRowsTests {
    /// A card of `show_chart` drawing kind, over three commits.
    static func chart(_ kind: Hubloo_V1_ChartKind = .line, series: [Hubloo_V1_ChartSeries]? = nil) -> Hubloo_V1_Card {
        .with {
            $0.cardID = "crd_5"
            $0.toolName = "show_chart"
            $0.title = "Cold start by commit"
            $0.fallbackText = "a41: main 412 ms, branch 405 ms"
            $0.symbol = "chart.xyaxis.line"
            $0.state = .shown
            $0.chart = .with { chart in
                chart.kind = kind
                chart.unit = "ms"
                chart.labels = ["a41", "a42", "a43"]
                chart.series =
                    series ?? [
                        .with {
                            $0.name = "main"
                            $0.values = [412, 416, 409]
                        },
                        .with {
                            $0.name = "branch"
                            $0.values = [405, 371, 352]
                        },
                    ]
            }
        }
    }

    @Test func aChartMapsItsSeriesOntoTheDesignSystem() throws {
        let content = try #require(CardRows.chartContent(Self.chart(.bar).chart))

        #expect(
            content
                == ChartCardContent(
                    kind: .bar, labels: ["a41", "a42", "a43"],
                    series: [
                        .init(name: "main", values: [412, 416, 409]), .init(name: "branch", values: [405, 371, 352]),
                    ],
                    unit: "ms"))
        for kind in [Hubloo_V1_ChartKind.line, .unspecified, .UNRECOGNIZED(7)] {
            #expect(CardRows.chartContent(Self.chart(kind).chart)?.kind == .line, "\(kind) draws lines")
        }
        let wrong = Hubloo_V1_ChartSeries.with { $0.values = [1] }
        #expect(CardRows.chartContent(Self.chart(series: [wrong]).chart) == nil, "no series holds a value per label")
    }

    @Test func aChartCardDrawsItsSeriesAndAHitPerPoint() {
        let laid = cardLayout(Self.chart())

        #expect(texts(laid).contains("Cold start by commit") && texts(laid).contains("branch"))
        #expect(!texts(laid).contains("a41: main 412 ms, branch 405 ms"), "the chart, not the fallback")
        #expect(laid.hits.map(\.action) == (0..<3).map { .command(ConversationLayouts.chartPointCommand($0)) })
        #expect(laid.spokenText.contains("Line chart, 2 series, 3 points"))

        let broken = cardLayout(Self.chart(series: []))
        #expect(texts(broken).contains("a41: main 412 ms, branch 405 ms"), "nothing to draw draws the fallback")
    }

    @Test func aClickOnAPointPinsItAndASecondLetsItGo() async {
        let (model, _) = model()
        let entry = Self.entry(Self.chart())

        await model.perform(card: ConversationLayouts.chartPointCommand(1), on: entry)
        #expect(model.cardState("itm_1").element == [CardRows.chartPointKey: "1"])
        let pinned = cardLayout(Self.chart(), state: model.cardState("itm_1"))
        #expect(Array(texts(pinned).suffix(3)) == ["a42", "main 416\u{00A0}ms", "branch 371\u{00A0}ms"])

        await model.perform(card: ConversationLayouts.chartPointCommand(2), on: entry)
        #expect(model.cardState("itm_1").element == [CardRows.chartPointKey: "2"], "another point moves the pin")
        await model.perform(card: ConversationLayouts.chartPointCommand(2), on: entry)
        #expect(model.cardState("itm_1").element.isEmpty, "the point pinned lets go")
        await model.perform(card: ConversationLayouts.chartPointCommand(3), on: entry)
        await model.perform(card: "card/chart/other", on: entry)
        #expect(model.cardState("itm_1") == CardRowState(), "a point the chart does not have")
        #expect(commands.cards.isEmpty, "a chart sends the agent nothing")
    }
}
