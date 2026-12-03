import AppKit
import Testing

@testable import DesignSystem

/// A canvas the conversation takes back from a row out of view goes to another row: its bands show
/// the new row from their top, whatever the row before left of them, as a canvas made for the row
/// shows it.
@Suite struct RowBandReuseTests {
    /// A row of 560 points with a fill at 520: its second band shows 48 points, the fill among them.
    private static var tallRow: RowLayout {
        var layout = RowLayout(width: 200, height: 560)
        layout.items = [.fill(CGRect(x: 0, y: 520, width: 200, height: 20), radius: 0, color: .addition)]
        return layout
    }

    @MainActor
    @Test func aCanvasTakenBackThenGivenToATallerRowShowsItsEndInItsPlace() throws {
        let container = FlippedRows(frame: CGRect(x: 0, y: 0, width: 200, height: 1_200))
        let window = Self.window(holding: container)
        defer { window.close() }
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        container.addSubview(canvas)
        var short = RowLayout(width: 200, height: 300)
        short.items = [.fill(CGRect(x: 0, y: 0, width: 200, height: 20), radius: 0, color: .addition)]
        canvas.rowLayout = short
        canvas.reach = container.bounds
        canvas.inView = container.bounds
        // Taken back as the conversation takes it, then given to a taller row in view.
        canvas.isHidden = true
        canvas.rowLayout = .empty(width: 0)
        canvas.isHidden = false
        canvas.frame = CGRect(x: 0, y: 0, width: 200, height: 576)
        canvas.rowLayout = Self.tallRow
        canvas.reach = container.bounds
        canvas.inView = CGRect(x: 0, y: 1, width: 200, height: 1_199)
        #expect(canvas.isDrawn(in: CGRect(x: 0, y: 0, width: 200, height: 576)), "drawn on the spot")
        let row = try Self.rendered(container)
        let reference = FlippedRows(frame: container.bounds)
        reference.addSubview(Fill(frame: CGRect(x: 0, y: 520, width: 200, height: 20)))
        let expected = try Self.rendered(reference)
        for line in [515, 525, 535, 545, 980, 990, 1_000, 1_010] {
            #expect(row(line) == expected(line), "line \(line)")
        }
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

/// FlippedRows holds views from its top, as the conversation does.
private final class FlippedRows: NSView {
    override var isFlipped: Bool { true }
}
