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
