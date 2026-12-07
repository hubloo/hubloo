import AppKit
import SwiftUI
import Testing

@testable import DesignSystem

/// The image of a whole row, as the screenshots of the cards and the drawn previews take it.
@Suite struct RowSnapshotTests {
    /// A row 30 by 20 points whose top half is a grey group.
    private let layout = RowLayout(
        width: 30, height: 20,
        items: [.fill(CGRect(x: 0, y: 0, width: 30, height: 10), radius: 0, color: .surfaceSecondary)])

    @Test func rowSnapshotRendersBothAppearances() throws {
        let aqua = try #require(NSAppearance(named: .aqua))
        let darkAqua = try #require(NSAppearance(named: .darkAqua))

        let light = try #require(RowSnapshot.image(of: layout, appearance: aqua, scale: 2, background: .surface))
        let dark = try #require(RowSnapshot.image(of: layout, appearance: darkAqua, scale: 2, background: .surface))

        #expect(light.width == 60 && light.height == 40)
        #expect(dark.width == 60 && dark.height == 40)
        let lightPixels = try #require(Pixels(light))
        let darkPixels = try #require(Pixels(dark))
        #expect(lightPixels.rgba(x: 10, y: 5) != darkPixels.rgba(x: 10, y: 5), "the items take the appearance")
        #expect(lightPixels.rgba(x: 10, y: 30) != darkPixels.rgba(x: 10, y: 30), "the background too")
        #expect(lightPixels.alpha(x: 10, y: 30) == 255, "the background fills the whole row")
    }

    @Test func aRowSnapshotWithoutABackgroundIsClearOutOfItsItems() throws {
        let aqua = try #require(NSAppearance(named: .aqua))

        let image = try #require(RowSnapshot.image(of: layout, appearance: aqua, scale: 1, background: nil))

        let pixels = try #require(Pixels(image))

        #expect(pixels.alpha(x: 10, y: 5) == 255)
        #expect(pixels.alpha(x: 10, y: 15) == 0)
    }

    @Test func aSnapshotDrawsItsSpinnersStillAndABandLeavesThemToTheirRing() throws {
        let aqua = try #require(NSAppearance(named: .aqua))
        let frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        let running = RowLayout(width: 20, height: 20, items: [.spinner(frame, color: .textSecondary)])
        // The pixels of an image that are not clear.
        func inked(_ image: CGImage) throws -> Int {
            let pixels = try #require(Pixels(image))
            return (0..<pixels.height).reduce(0) { count, row in
                count + (0..<pixels.width).filter { pixels.alpha(x: $0, y: row) > 0 }.count
            }
        }

        let snapshot = try #require(RowSnapshot.image(of: running, appearance: aqua, scale: 2, background: nil))
        let paint = RowPaint(
            layout: running, origin: .zero, hovered: nil, isHovered: false, selectedRanges: [:], appearance: aqua,
            scale: 2, colorSpace: try #require(CGColorSpace(name: CGColorSpace.sRGB)))
        let band = try #require(RowPainter.image(of: paint, in: frame))

        let pixels = try #require(Pixels(snapshot))
        // The ring: on its line at the right, where it starts, and open in its middle.
        let radius = (10 - SpinnerRing.lineWidth(side: 20)) * 2
        #expect(pixels.alpha(x: Int(20 + radius), y: 20) > 0, "the ring is drawn")
        #expect(pixels.alpha(x: 20, y: 20) == 0, "open in its middle")
        #expect(try inked(snapshot) > 0)
        #expect(try inked(band) == 0, "the conversation turns it on a layer of its own")
    }

    @MainActor
    @Test func aDrawnPreviewTakesTheColorSchemeOfItsEnvironment() throws {
        func render(_ scheme: ColorScheme) throws -> Pixels {
            let renderer = ImageRenderer(
                content: DrawnPreview(width: 30) { width in
                    RowLayout(
                        width: width, height: 20,
                        items: [
                            .fill(CGRect(x: 0, y: 0, width: width, height: 20), radius: 0, color: .surfaceSecondary)
                        ])
                }
                .environment(\.colorScheme, scheme))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            return try #require(Pixels(image))
        }

        let light = try render(.light)
        let dark = try render(.dark)

        #expect(light.width == 60 && light.height == 40)
        #expect(light.rgba(x: 30, y: 20) != dark.rgba(x: 30, y: 20))
    }
}
