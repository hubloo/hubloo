import AppKit
import Testing

@testable import DesignSystem

/// A band shows its image from its top, as AppKit draws a flipped view, whatever the band went
/// through before or after the image came: made at no width, taken through no width, shown before
/// it stood in a window, hidden, moved to another view. AppKit changes the geometry of the layer of
/// a view through some of these, and settles it only as the window next displays.
@Suite struct RowBandFlipTests {
    /// How a band comes to show its image.
    enum Transition: String, CaseIterable, CustomTestStringConvertible {
        case madeAtItsWidth
        case madeAtNoWidth
        case throughNoWidthAfterShowing
        case shownBeforeItStandsInAWindow
        case hiddenThenShown
        case movedToAnotherView

        var testDescription: String { rawValue }
    }

    /// The second band of a row of 560 points, from 512 down: its image covers 48 points, with a
    /// fill at 520 to 540.
    private static let bandFrame = CGRect(x: 0, y: 512, width: 200, height: 512)

    @MainActor
    @Test(arguments: Transition.allCases)
    func aBandShowsItsImageFromItsTop(after transition: Transition) throws {
        let container = Flipped(frame: CGRect(x: 0, y: 0, width: 200, height: 1_200))
        let window = Self.window(holding: container)
        defer { window.close() }
        let band: RowBand
        switch transition {
        case .madeAtItsWidth:
            band = RowBand(frame: Self.bandFrame)
            container.addSubview(band)
            try Self.show(in: band)
        case .madeAtNoWidth:
            band = RowBand(frame: CGRect(x: 0, y: 512, width: 0, height: 512))
            container.addSubview(band)
            band.frame = Self.bandFrame
            try Self.show(in: band)
        case .throughNoWidthAfterShowing:
            band = RowBand(frame: Self.bandFrame)
            container.addSubview(band)
            try Self.show(in: band)
            band.frame = CGRect(x: 0, y: 512, width: 0, height: 512)
            band.frame = Self.bandFrame
            try Self.show(in: band)
        case .shownBeforeItStandsInAWindow:
            band = RowBand(frame: Self.bandFrame)
            try Self.show(in: band)
            container.addSubview(band)
        case .hiddenThenShown:
            band = RowBand(frame: Self.bandFrame)
            container.addSubview(band)
            band.isHidden = true
            try Self.show(in: band)
            band.isHidden = false
        case .movedToAnotherView:
            let first = Flipped(frame: container.bounds)
            container.addSubview(first)
            band = RowBand(frame: Self.bandFrame)
            first.addSubview(band)
            try Self.show(in: band)
            band.removeFromSuperview()
            first.removeFromSuperview()
            container.addSubview(band)
        }
        #expect(band.hasImage)
        let row = try Self.rendered(container)
        let reference = Flipped(frame: container.bounds)
        reference.addSubview(Fill(frame: CGRect(x: 0, y: 520, width: 200, height: 20)))
        let expected = try Self.rendered(reference)
        for line in [515, 525, 535, 545, 980, 990, 1_000, 1_010] {
            #expect(row(line) == expected(line), "line \(line)")
        }
    }

    /// Draws the part of the row the band covers, as the band's renderer does, and shows it.
    @MainActor
    private static func show(in band: RowBand) throws {
        var layout = RowLayout(width: 200, height: 560)
        layout.items = [.fill(CGRect(x: 0, y: 520, width: 200, height: 20), radius: 0, color: .addition)]
        let paint = RowPaint(
            layout: layout, origin: .zero, hovered: nil, isHovered: false, selectedRanges: [:],
            appearance: try #require(NSAppearance(named: .aqua)), scale: 2,
            colorSpace: try #require(CGColorSpace(name: CGColorSpace.sRGB)))
        let drawn = CGRect(x: 0, y: 512, width: 200, height: 48)
        let image = try #require(RowPainter.image(of: paint, in: drawn))
        band.show(image, scale: 2, from: layout)
    }

    @MainActor
    private static func window(holding view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: -10_000, y: -10_000, width: view.frame.width, height: view.frame.height),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.wantsLayer = true
        return window
    }

    /// The alpha of the pixels of each line of a view, from its top, as its window composes its
    /// layers.
    @MainActor
    private static func rendered(_ view: NSView) throws -> (Int) -> UInt8 {
        let window = view.window ?? Self.window(holding: view)
        let width = Int(view.frame.width)
        let height = Int(view.frame.height)
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        try #require(view.layer).render(in: context)
        let pixels = Array(
            UnsafeBufferPointer(
                start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: width * height * 4))
        // The context holds its last line of points first.
        return { line in pixels[(height - 1 - line) * width * 4 + 4 * 10 + 3] }
    }
}

/// Fill is a flipped view filled whole, as AppKit draws it into its layer.
private final class Fill: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
    }
}

/// Flipped holds views from its top, as the conversation does.
private final class Flipped: NSView {
    override var isFlipped: Bool { true }
}
