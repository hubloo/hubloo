import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The metrics card: its figures mapped onto the tiles of the design system, what their deltas
/// compare with in the tag of its header.
extension CardRowsTests {
    /// A figure of a metrics card, nil delta for one that is not compared.
    static func tile(
        _ label: String, _ value: Double, unit: String = "", decimals: Int32 = 0, delta: Double? = nil,
        better: Hubloo_V1_MetricsBetter = .unspecified, history: [Double] = []
    ) -> Hubloo_V1_MetricsTile {
        .with { tile in
            tile.label = label
            tile.value = value
            tile.unit = unit
            tile.decimals = decimals
            if let delta { tile.delta = delta }
            tile.better = better
            tile.history = history
        }
    }

    /// A card of `show_metrics` showing tiles, compared with baseline.
    static func metrics(_ tiles: [Hubloo_V1_MetricsTile], baseline: String = "") -> Hubloo_V1_Card {
        .with {
            $0.cardID = "crd_4"
            $0.toolName = "show_metrics"
            $0.title = "After the dependency cache"
            $0.fallbackText = "Build time: 48 s (-9 s vs main)"
            $0.symbol = "gauge.with.dots.needle.33percent"
            $0.state = .shown
            $0.metrics = .with {
                $0.tiles = tiles
                $0.baseline = baseline
            }
        }
    }

    @Test func aMetricsCardMapsItsFiguresOntoTheDesignSystem() throws {
        let card = Self.metrics(
            [
                Self.tile("Build time", 48, unit: "s", delta: -9, better: .lower, history: [61, 57, 48]),
                Self.tile("Coverage", 82.4, unit: "%", decimals: 1, delta: 1.3, better: .higher),
                Self.tile("Tests", 1284, delta: 0, better: .UNRECOGNIZED(7)),
                Self.tile("Files", 12, decimals: 40),
            ], baseline: "main")

        let content = try #require(CardRows.metricsContent(card.metrics))

        #expect(content.tiles.map(\.label) == ["Build time", "Coverage", "Tests", "Files"])
        #expect(content.tiles.map(\.value) == [48, 82.4, 1284, 12])
        #expect(content.tiles.map(\.unit) == ["s", "%", nil, nil], "an empty unit is none")
        #expect(content.tiles.map(\.delta) == [-9, 1.3, 0, nil], "a zero delta is still a delta, an unset one none")
        #expect(content.tiles.map(\.better) == [.lower, .higher, .neither, .neither], "a way of a newer service")
        #expect(content.tiles.map(\.decimals) == [0, 1, 0, 6], "the decimals as the service caps them")
        #expect(content.tiles[0].history == [61, 57, 48])
        #expect(content.baseline == "main")
        let unbased = try #require(CardRows.metricsContent(Self.metrics([Self.tile("Tests", 1)]).metrics))
        #expect(unbased.baseline == nil, "an empty baseline is none")
        #expect(CardRows.metricsContent(Self.metrics([]).metrics) == nil, "no figure draws the fallback")
    }

    @Test func aMetricsCardDrawsItsTilesAndSaysTheirTones() {
        let card = Self.metrics(
            [
                Self.tile("Build time", 48, unit: "s", delta: -9, better: .lower, history: [61, 57, 48]),
                Self.tile("Binary size", 14.2, unit: "MB", decimals: 1, delta: 0.3, better: .lower),
            ], baseline: "main")

        let laid = cardLayout(card)

        #expect(texts(laid).contains("After the dependency cache") && texts(laid).contains("48 s"))
        #expect(texts(laid).contains("\u{00B7} compared with main"), "the tag of the header")
        #expect(!texts(laid).contains("Build time: 48 s (-9 s vs main)"), "the tiles, not the fallback")
        #expect(laid.spokenText.contains("Build time, 48 s, down 9 s, 16%, better"))
        #expect(laid.spokenText.contains("Binary size, 14.2 MB, up 0.3 MB, 2.2%, worse"))
        #expect(laid.hits.isEmpty, "a metrics card asks nothing")

        let empty = cardLayout(Self.metrics([]))
        #expect(texts(empty).contains("Build time: 48 s (-9 s vs main)"), "a card without figures draws its fallback")
    }
}
