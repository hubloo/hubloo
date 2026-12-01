import AppKit
import Testing

@testable import DesignSystem

/// The bands of a row show images drawn away from the main thread: drawn at once for a band in
/// view, the top of the row at their top, the way up AppKit draws a flipped view, and no taller
/// than the row.
@Suite struct RowBandTests {
    @MainActor
    @Test func aBandInViewShowsItsImageAtOnceTheTopOfTheRowAtItsTop() throws {
        var layout = RowLayout(width: 200, height: 300)
        layout.items = [.fill(CGRect(x: 0, y: 0, width: 200, height: 20), radius: 0, color: .addition)]
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        canvas.rowLayout = layout
        canvas.inView = CGRect(x: 0, y: 0, width: 200, height: 300)
        canvas.reach = CGRect(x: 0, y: 0, width: 200, height: 300)
        #expect(canvas.isDrawn(in: CGRect(x: 0, y: 0, width: 200, height: 300)), "drawn on the spot")
        let band = try #require(canvas.subviews.first as? RowBand)
        let image = try #require(band.image)
        // The first rows of pixels hold the fill at the top of the row, the last ones nothing.
        let context = try #require(
            CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        // A bitmap context keeps the top of the image drawn upright in its first row of memory.
        let alpha = { (row: Int) in pixels[row * image.width * 4 + 4 * 10 + 3] }
        #expect(alpha(1) > 200, "the fill at the top")
        #expect(alpha(image.height - 2) == 0, "nothing at the bottom")
    }

    @MainActor
    @Test func aBandShowsItsImageAsAppKitDrawsAFlippedView() throws {
        // The same fill at the top of a row, shown by a band and drawn by a flipped view: Core
        // Animation shows both the same way up.
        var layout = RowLayout(width: 200, height: 300)
        layout.items = [.fill(CGRect(x: 0, y: 0, width: 200, height: 20), radius: 0, color: .addition)]
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        canvas.rowLayout = layout
        canvas.inView = canvas.bounds
        canvas.reach = canvas.bounds
        let band = try rendered(canvas)
        let reference = try rendered(TopFill(frame: CGRect(x: 0, y: 0, width: 200, height: 300)))
        #expect(band(2) == reference(2))
        #expect(band(297) == reference(297))
        #expect(band(2) != band(297), "the fill shows at one end alone")
    }

    @MainActor
    @Test func aRowShorterThanABandShowsItselfAtItsTopAlone() throws {
        // A row of 100 points in a band of 512: its image covers the row, at the top of the band.
        var layout = RowLayout(width: 200, height: 100)
        layout.items = [.fill(CGRect(x: 0, y: 80, width: 200, height: 20), radius: 0, color: .addition)]
        let container = FlippedView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        container.addSubview(canvas)
        canvas.rowLayout = layout
        canvas.inView = canvas.bounds
        canvas.reach = canvas.bounds
        let band = try #require(canvas.subviews.first as? RowBand)
        let image = try #require(band.image)
        #expect(image.height * 200 == image.width * 100, "the row alone, not the whole band")
        let row = try rendered(container)
        let referenceView = FlippedView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        referenceView.addSubview(TopFill(frame: CGRect(x: 0, y: 80, width: 200, height: 20)))
        let reference = try rendered(referenceView)
        for line in [2, 85, 95, 150, 297] { #expect(row(line) == reference(line), "line \(line)") }
    }

    @MainActor
    @Test func aRowThatGrowsAfterItTookItsLayoutShowsAllOfIt() throws {
        // The conversation gives a row its layout while the row is still at the height estimated
        // for it, then its height.
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        canvas.rowLayout = .empty(width: 200)
        canvas.inView = CGRect(x: 0, y: 0, width: 200, height: 400)
        canvas.reach = CGRect(x: 0, y: 0, width: 200, height: 400)
        canvas.rowLayout = Self.fills(at: [0, 250])
        canvas.frame.size.height = 316
        canvas.layout()
        #expect(canvas.isDrawn(in: canvas.bounds), "the image covers the row")
        let band = try #require(canvas.subviews.first as? RowBand)
        let alpha = try Self.alpha(of: try #require(band.image), points: 300)
        #expect(alpha(260) > 200, "the fill below the estimated height shows")
    }

    @MainActor
    @Test func aRowShowsAsDrawnOnlyWhenItsImagesCoverIt() throws {
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        canvas.rowLayout = Self.fills(at: [0], height: 100)
        canvas.inView = CGRect(x: 0, y: 0, width: 200, height: 400)
        canvas.reach = CGRect(x: 0, y: 0, width: 200, height: 400)
        #expect(canvas.isDrawn(in: canvas.bounds))
        // A taller layout whose image is still to come: the band shows an image, not all of the row.
        canvas.inView = .zero
        canvas.rowLayout = Self.fills(at: [0, 250])
        canvas.frame.size.height = 316
        canvas.layout()
        #expect(!canvas.isDrawn(in: canvas.bounds), "the image of the shorter layout covers part of the row")
    }

    @MainActor
    @Test func aBandInViewDrawsAChangeThatMovesTheRowOnTheSpot() throws {
        // A fold, or another reading size, moves what the row shows: the image at the old place
        // would show it wrong, not merely late.
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        canvas.rowLayout = Self.fills(at: [0, 100])
        canvas.inView = canvas.bounds
        canvas.reach = canvas.bounds
        let band = try #require(canvas.subviews.first as? RowBand)
        let first = try #require(band.image)
        canvas.rowLayout = Self.fills(at: [0, 150])
        #expect(band.image !== first, "drawn before the next frame")
        let alpha = try Self.alpha(of: try #require(band.image), points: 300)
        #expect(alpha(155) > 200)
        #expect(alpha(105) == 0)
    }

    @MainActor
    @Test func aBandInViewDrawsANewWidthAwayFromTheMainThreadShowingItsImageMeanwhile() async throws {
        // A resize brings a new width frame after frame: the band shows the image it has until the
        // new one, drawn away from the main thread, comes.
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        canvas.rowLayout = Self.fills(at: [0])
        canvas.inView = canvas.bounds
        canvas.reach = canvas.bounds
        let band = try #require(canvas.subviews.first as? RowBand)
        let first = try #require(band.image)
        var wider = Self.fills(at: [0])
        wider.width = 260
        canvas.rowLayout = wider
        #expect(band.image === first, "the former image shows meanwhile")
        #expect(band.frame.width == 260)
        await BandRenderer.drawingsLanded()
        let image = try #require(band.image)
        #expect(image !== first, "the new image comes")
        #expect(CGFloat(image.width) / CGFloat(first.width) == CGFloat(260) / 200)
    }

    @MainActor
    @Test func aBandInViewDrawsANewZoomOnTheSpot() throws {
        // A zoom comes once, at another width too: the image of the zoom before, its text at
        // another size, never shows.
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        canvas.rowLayout = Self.fills(at: [0])
        canvas.inView = canvas.bounds
        canvas.reach = canvas.bounds
        let band = try #require(canvas.subviews.first as? RowBand)
        let first = try #require(band.image)
        var zoomed = Zoom.with(Zoom(percent: 120)) { Self.fills(at: [0]) }
        zoomed.width = 240
        canvas.rowLayout = zoomed
        let image = try #require(band.image)
        #expect(image !== first, "drawn on the spot")
        #expect(CGFloat(image.width) / CGFloat(first.width) == CGFloat(240) / 200)
    }

    @MainActor
    @Test func aBandInViewDrawsAnotherAppearanceOnTheSpot() throws {
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        canvas.appearance = NSAppearance(named: .aqua)
        canvas.rowLayout = Self.fills(at: [0])
        canvas.inView = canvas.bounds
        canvas.reach = canvas.bounds
        let band = try #require(canvas.subviews.first as? RowBand)
        let first = try #require(band.image)
        canvas.appearance = NSAppearance(named: .darkAqua)
        #expect(band.image !== first, "drawn before the next frame")
    }

    @Test func aDrawingOfAFormerWidthShowsWhenNewerThanTheImageShown() {
        // A resize asks a band for a width each frame: a drawing finished for a width it left
        // since still shows, newer than the image shown, until the latest comes.
        let ticket = BandTicket()
        let shown = ticket.advance()
        #expect(ticket.takes(shown))
        let older = ticket.advance(isProgression: true)
        let newer = ticket.advance(isProgression: true)
        let latest = ticket.advance(isProgression: true)
        #expect(!ticket.isCurrent(newer), "superseded, the drawing of newer would not start")
        #expect(ticket.takes(newer), "newer than the image shown")
        #expect(!ticket.takes(older), "older than the image shown")
        #expect(!ticket.takes(newer), "shown already")
        #expect(ticket.takes(latest))
    }

    @MainActor
    @Test func aDrawingOfAFormerWidthIsLetGoAfterAnOrdinaryRedraw() {
        // A redraw that is no progression, as a hover or another row taking the canvas, lets go
        // of every drawing asked for before it.
        let band = RowBand(frame: .zero)
        let resized = band.ticket.advance(isProgression: true)
        let redrawn = band.ticket.advance()
        #expect(!band.ticket.takes(resized))
        #expect(band.ticket.takes(redrawn))
        // So does a band letting go of its image.
        let resizedAgain = band.ticket.advance(isProgression: true)
        band.clear()
        #expect(!band.ticket.takes(resizedAgain))
    }

    @MainActor
    @Test func onlyAChangeThatMovesTheRowMovesIt() {
        #expect(RowCanvas.moves(from: Self.fills(at: [0, 100]), to: Self.fills(at: [0, 150])))
        #expect(!RowCanvas.moves(from: Self.fills(at: [0, 100]), to: Self.fills(at: [0, 100, 200])))
        let written = (1...4).map { "Paragraph \($0) of the answer." }.joined(separator: "\n\n")
        let memo = MarkdownMemoLayout()
        let before = MarkdownLayout(readingSize: .medium, key: "m").layout(
            .render(written, isComplete: false), width: 400, memo: memo)
        let after = MarkdownLayout(readingSize: .medium, key: "m").layout(
            .render(written + " And more of it.\n\nThen more.", isComplete: false), width: 400, memo: memo)
        #expect(!RowCanvas.moves(from: before, to: after), "the text being written grows the end of the row")
        let larger = MarkdownLayout(readingSize: .large, key: "m").layout(.render(written), width: 400)
        #expect(RowCanvas.moves(from: before, to: larger), "another reading size moves it")
    }

    @MainActor
    @Test func aBandThatOnlyMovesKeepsItsImage() throws {
        // A row centered in a wider one moves its bands as the window resizes, with nothing to draw.
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        canvas.rowLayout = Self.fills(at: [0])
        canvas.inView = canvas.bounds
        canvas.reach = canvas.bounds
        let band = try #require(canvas.subviews.first as? RowBand)
        let first = try #require(band.image)
        let ticket = band.ticket.advance()
        canvas.frame.size.width = 400
        canvas.inView = canvas.bounds
        canvas.reach = canvas.bounds
        canvas.layout()
        #expect(band.frame.minX == 100, "the band moved")
        #expect(band.image === first)
        #expect(band.ticket.isCurrent(ticket), "nothing drew it again")
    }

    @MainActor
    @Test func aBandLetGoLetsGoOfTheDrawingsToCome() {
        // The drawings queued for the bands of a conversation that closes are let go.
        let (ticket, version) = autoreleasepool { () -> (BandTicket, Int) in
            let band = RowBand(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
            return (band.ticket, band.ticket.advance())
        }
        #expect(!ticket.isCurrent(version))
    }

    /// A row with a fill 20 points tall at each height given.
    static func fills(at tops: [CGFloat], height: CGFloat = 300) -> RowLayout {
        var layout = RowLayout(width: 200, height: height)
        layout.items = tops.map { .fill(CGRect(x: 0, y: $0, width: 200, height: 20), radius: 0, color: .addition) }
        return layout
    }

    /// The alpha of the pixels of an image, by row of points from its top, read near its left.
    private static func alpha(of image: CGImage, points: CGFloat) throws -> (Int) -> UInt8 {
        let context = try #require(
            CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = Array(
            UnsafeBufferPointer(
                start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                count: image.width * image.height * 4))
        let scale = CGFloat(image.height) / points
        // A bitmap context keeps the top of the image drawn upright in its first row of memory.
        return { row in
            let line = min(Int(CGFloat(row) * scale), image.height - 1)
            return pixels[line * image.width * 4 + 4 * 10 + 3]
        }
    }

    /// The alpha of the pixels of each row of a view, as its window composes its layers.
    @MainActor
    private func rendered(_ view: NSView) throws -> (Int) -> UInt8 {
        let window = NSWindow(
            contentRect: CGRect(x: -10_000, y: -10_000, width: 200, height: 300), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.wantsLayer = true
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        let context = try #require(
            CGContext(
                data: nil, width: 200, height: 300, bitsPerComponent: 8, bytesPerRow: 200 * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        try #require(view.layer).render(in: context)
        window.close()
        let pixels = Array(
            UnsafeBufferPointer(
                start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: 200 * 300 * 4))
        return { row in pixels[row * 200 * 4 + 4 * 10 + 3] }
    }
}

/// TopFill is a flipped view that draws a fill at its top, as AppKit draws it into its layer.
private final class TopFill: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        CGRect(x: 0, y: 0, width: bounds.width, height: 20).fill()
    }
}

/// FlippedView holds views from its top, as the conversation does.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

extension RowBandTests {
    @MainActor
    @Test func aBandInViewDrawsANewWidthOnTheSpotWhereTheRowGrewPastItsImage() throws {
        // A narrower width wraps the text on more lines: the former image would leave the bottom
        // of the row in view without drawing until the new one came.
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        canvas.rowLayout = Self.fills(at: [0], height: 200)
        canvas.inView = canvas.bounds
        canvas.reach = canvas.bounds
        let band = try #require(canvas.subviews.first as? RowBand)
        let first = try #require(band.image)
        var narrower = Self.fills(at: [0, 260], height: 300)
        narrower.width = 180
        canvas.rowLayout = narrower
        let image = try #require(band.image)
        #expect(image !== first, "drawn on the spot")
        #expect(canvas.isDrawn(in: canvas.bounds))

        // Out of view, the grown part waits for the image drawn away from the main thread.
        canvas.inView = CGRect(x: 0, y: 0, width: 300, height: 100)
        var narrowest = Self.fills(at: [0, 260, 360], height: 400)
        narrowest.width = 160
        canvas.rowLayout = narrowest
        #expect(band.image === image, "the former image shows meanwhile")
    }
}
