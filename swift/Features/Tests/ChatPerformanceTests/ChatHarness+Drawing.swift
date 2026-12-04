import AppKit
import DesignSystem
import FeatureTesting
import QuartzCore

@testable import Chat

/// What the canvases of the conversation show, as Core Animation renders the window: each band an
/// image of the layout of its row, within the frame of the row. A band shows its image from its
/// top, and the last band of a row reaches below the row, as tall as the others: an image shown
/// out of its place would cover the rows under its row.
extension ChatHarness {
    /// The rows in view whose bands show an image of another layout than theirs, or show their
    /// drawing below their frame.
    func drawingProblems(of document: TranscriptDocument) -> [String] {
        guard let root = document.layer, let scrollView else { return [] }
        let visible = scrollView.contentView.bounds
        let rows = document.indices(in: visible).compactMap { index in document.canvas(at: index).map { (index, $0) } }
        // A band shows the image it has, of the layout before or at the width before, until its own
        // comes from away from the main thread: the rows in view show their layout once theirs
        // land. The wait follows those rows alone, whose bands draw first, not every drawing the
        // process asked, which a busy machine takes far longer to drain.
        runMainLoop { rows.allSatisfy { $0.1.showsItsLayout } }
        let layers = document.subviews.compactMap { ($0 as? RowCanvas)?.layer }
        var problems: [String] = []
        var seen = false
        for (index, canvas) in rows {
            guard let layer = canvas.layer else { continue }
            if !canvas.showsItsLayout { problems.append("row \(index) shows the drawing of another layout") }
            let bands = canvas.drawnBandFrames
            let reach = bands.reduce(CGRect.null) { $0.union($1) }
            guard let first = bands.min(by: { $0.minY < $1.minY }), reach.maxY > canvas.bounds.maxY + 0.5 else {
                continue
            }
            // The first row drawn shows ink within its first band: what follows sees what the rows
            // show.
            if !seen {
                seen = true
                let top = first.intersection(canvas.bounds)
                if Self.shownPoints(of: layer, in: top, among: layers, root: root) == 0 {
                    problems.append("row \(index) shows nothing of its drawing")
                }
            }
            // Below the row, down to the bottom of its last band, where the reader sees it.
            let below = CGRect(
                x: 0, y: canvas.bounds.maxY, width: canvas.bounds.width, height: reach.maxY - canvas.bounds.maxY
            ).intersection(canvas.convert(visible, from: document))
            guard !below.isNull else { continue }
            let points = Self.shownPoints(of: layer, in: below, among: layers, root: root)
            if points > 0 { problems.append("row \(index) shows \(points) points of its drawing below its frame") }
        }
        return problems
    }

    /// The scale the document renders at to tell where a row shows ink: a quarter of a pixel per
    /// point still sees a line of text, in a sixteenth of the pixels.
    private static let inkScale: CGFloat = 0.25

    /// The points, from top to bottom, of a region of a layer, in its coordinates, where the root
    /// renders ink with the layers beside it hidden: what the layer shows there. The document draws
    /// nothing of its own, so any ink there is the layer's.
    static func shownPoints(of layer: CALayer, in region: CGRect, among layers: [CALayer], root: CALayer) -> Int {
        let area = layer.convert(region, to: root).integral
        guard area.width > 0, area.height > 0 else { return 0 }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let others = layers.filter { $0 !== layer && !$0.isHidden }
        for other in others { other.isHidden = true }
        defer { for other in others { other.isHidden = false } }
        let (pixels, width) = rendered(root, area)
        guard width > 0 else { return 0 }
        return Int((CGFloat(inkedLines(of: pixels, width: width)) / inkScale).rounded())
    }

    /// The lines of pixels, width pixels each, where any pixel is not transparent. A plain loop over
    /// the bytes: the debug build of the tests runs the iterators and the arrays of the standard
    /// library unspecialized, many times slower, and every check of the conversation reads these
    /// pixels.
    private static func inkedLines(of pixels: [UInt8], width: Int) -> Int {
        let length = width * 4
        return pixels.withUnsafeBufferPointer { buffer in
            guard let bytes = buffer.baseAddress else { return 0 }
            var lines = 0
            var start = 0
            while start + length <= buffer.count {
                var alpha = start + 3
                while alpha < start + length {
                    if bytes[alpha] != 0 {
                        lines += 1
                        break
                    }
                    alpha += 4
                }
                start += length
            }
            return lines
        }
    }

    /// The pixels of an area of the root layer, at the scale that tells ink, and how many there are
    /// on a line.
    private static func rendered(_ root: CALayer, _ area: CGRect) -> (pixels: [UInt8], width: Int) {
        let width = max(Int((area.width * inkScale).rounded(.up)), 1)
        let height = max(Int((area.height * inkScale).rounded(.up)), 1)
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return ([], 0) }
        context.scaleBy(x: inkScale, y: inkScale)
        context.translateBy(x: -area.minX, y: -area.minY)
        root.render(in: context)
        guard let data = context.data else { return ([], 0) }
        let pixels = Array(
            UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
        return (pixels, width)
    }
}
