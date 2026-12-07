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
