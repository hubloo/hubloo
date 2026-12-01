#if os(macOS)
    import AppKit
    import Synchronization

    /// RowPaint is what a band of a row draws, taken on the main thread and drawn on any: the
    /// layout, where it stands in the row, what the pointer and the selection show of it.
    struct RowPaint: @unchecked Sendable {
        let layout: RowLayout
        let origin: CGPoint
        let hovered: Int?
        let isHovered: Bool
        let selectedRanges: [Int: NSRange]
        /// The appearance the colors resolve in.
        let appearance: NSAppearance
        /// The scale of the screen the image shows on.
        let scale: CGFloat
        /// The color space of the window the image shows in.
        let colorSpace: CGColorSpace
    }

    /// RowPainter draws a row from its layout, on any thread: the bands of a row render it away from
    /// the main thread, at the zoom the row was laid out at.
    enum RowPainter {
        /// Draws the part of the row in a rectangle of the row, into the current context.
        static func paint(_ paint: RowPaint, dirty dirtyRect: CGRect, in context: CGContext) {
            Zoom.with(paint.layout.zoom) { paintAtZoom(paint, dirty: dirtyRect, in: context) }
        }

        private static func paintAtZoom(_ paint: RowPaint, dirty dirtyRect: CGRect, in context: CGContext) {
            let layout = paint.layout
            context.saveGState()
            context.translateBy(x: paint.origin.x, y: paint.origin.y)
            let dirty = dirtyRect.offsetBy(dx: -paint.origin.x, dy: -paint.origin.y)
            if let hovered = paint.hovered, layout.hits.indices.contains(hovered),
                let fill = layout.hits[hovered].hoverFill
            {
                let hit = layout.hits[hovered]
                Self.fill(hit.frame, radius: hit.radius, color: fill.nsColor)
            }
            var order = 0
            for item in layout.items {
                if case .text(let block, let point, let clip) = item, block.isSelectable {
                    if let range = paint.selectedRanges[order], range.length > 0 {
                        NativeColor.selection.nsColor.setFill()
                        // A folded text draws its selection within its fold, as it draws its text.
                        for rect in block.rects(for: range) {
                            let placed = rect.offsetBy(dx: point.x, dy: point.y)
                            (clip.map { placed.intersection($0) } ?? placed).fill()
                        }
                    }
                    order += 1
                }
                Self.draw(item, in: context, dirty: dirty)
            }
            if paint.isHovered {
                for item in layout.hoverItems { Self.draw(item, in: context, dirty: dirty) }
            }
            context.restoreGState()
        }

        /// The image of a band of a row: the part of the row in frame, given in the coordinates of
        /// the row, drawn at a scale and in a color space, its first row of pixels the top of the band.
        static func image(of paint: RowPaint, in frame: CGRect) -> CGImage? {
            let scale = paint.scale
            let width = Int((frame.width * scale).rounded(.up))
            let height = Int((frame.height * scale).rounded(.up))
            guard width > 0, height > 0,
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: paint.colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            // The glyphs as SwiftUI draws the text of the design system, the same weight: smoothed
            // into an eight-bit backing.
            context.setAllowsFontSmoothing(true)
            context.setShouldSmoothFonts(true)
            // The coordinates of the row, flipped: y grows down from the top of the band.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            context.translateBy(x: -frame.minX, y: -frame.minY)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            paint.appearance.performAsCurrentDrawingAppearance {
                Self.paint(paint, dirty: frame, in: context)
            }
            NSGraphicsContext.restoreGraphicsState()
            return context.makeImage()
        }

        // One case per kind of item: the switch grows with them, and stays exhaustive.
        // swiftlint:disable:next cyclomatic_complexity
        static func draw(_ item: DrawItem, in context: CGContext, dirty: CGRect) {
            switch item {
            case .fill(let rect, let radius, let color):
                guard rect.intersects(dirty) else { return }
                fill(rect, radius: radius, color: color.nsColor)
            case .bubble(let rect, let color):
                guard rect.intersects(dirty) else { return }
                color.nsColor.setFill()
                bubblePath(rect).fill()
            case .text(let block, let point, let clip):
                let frame = CGRect(origin: point, size: block.size)
                guard frame.intersects(dirty) else { return }
                let visible = dirty.offsetBy(dx: -point.x, dy: -point.y)
                if let clip {
                    context.saveGState()
                    context.clip(to: clip)
                    block.draw(at: point, in: visible)
                    context.restoreGState()
                } else {
                    block.draw(at: point, in: visible)
                }
            case .symbol(let symbol, let rect, let size, let color, let rotation):
                guard rect.intersects(dirty), let image = SymbolImages.image(symbol, size: size, color: color) else {
                    return
                }
                let drawn = CGRect(
                    x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2, width: image.size.width,
                    height: image.size.height)
                if rotation == 0 {
                    image.draw(
                        in: drawn, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                } else {
                    context.saveGState()
                    context.translateBy(x: rect.midX, y: rect.midY)
                    context.rotate(by: rotation * .pi / 180)
                    image.draw(
                        in: drawn.offsetBy(dx: -rect.midX, dy: -rect.midY), from: .zero, operation: .sourceOver,
                        fraction: 1,
                        respectFlipped: true, hints: nil)
                    context.restoreGState()
                }
            case .spinner:
                return
            case .image(let image, let rect, let radius):
                guard rect.intersects(dirty) else { return }
                draw(image, in: rect, radius: radius, context: context)
            case .fade(let rect, let color):
                guard rect.intersects(dirty) else { return }
                let resolved = color.nsColor
                NSGradient(starting: resolved.withAlphaComponent(0), ending: resolved)?.draw(in: rect, angle: 90)
            }
        }

        /// Draws an image filling a rounded rectangle, cropped to it.
        static func draw(_ image: RowImage, in rect: CGRect, radius: CGFloat, context: CGContext) {
            context.saveGState()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
            // The row is drawn flipped, y growing down: the image is flipped back about its frame.
            let drawn = image.filling(rect)
            context.translateBy(x: 0, y: drawn.minY + drawn.maxY)
            context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .high
            context.draw(image.image, in: drawn)
            context.restoreGState()
        }

        static func fill(_ rect: CGRect, radius: CGFloat, color: NSColor) {
            color.setFill()
            if radius > 0 {
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            } else {
                rect.fill()
            }
        }

        /// The bubble: rounded corners, the bottom right one tighter.
        static func bubblePath(_ rect: CGRect) -> NSBezierPath {
            let large = min(Radius.card, rect.height / 2, rect.width / 2)
            let small = min(Radius.tight, large)
            let path = NSBezierPath()
            path.move(to: CGPoint(x: rect.minX + large, y: rect.minY))
            path.line(to: CGPoint(x: rect.maxX - large, y: rect.minY))
            path.appendArc(
                withCenter: CGPoint(x: rect.maxX - large, y: rect.minY + large), radius: large, startAngle: 270,
                endAngle: 0)
            path.line(to: CGPoint(x: rect.maxX, y: rect.maxY - small))
            path.appendArc(
                withCenter: CGPoint(x: rect.maxX - small, y: rect.maxY - small), radius: small, startAngle: 0,
                endAngle: 90)
            path.line(to: CGPoint(x: rect.minX + large, y: rect.maxY))
            path.appendArc(
                withCenter: CGPoint(x: rect.minX + large, y: rect.maxY - large), radius: large, startAngle: 90,
                endAngle: 180)
            path.line(to: CGPoint(x: rect.minX, y: rect.minY + large))
            path.appendArc(
                withCenter: CGPoint(x: rect.minX + large, y: rect.minY + large), radius: large, startAngle: 180,
                endAngle: 270)
            path.close()
            return path
        }
    }

    /// RowBand is a slice of a row with a layer of its own, which shows an image of the part of the
    /// row it covers: the image is drawn away from the main thread, so a band coming into reach as
    /// the reader scrolls costs the main thread nothing to draw, nor Core Animation anything to
    /// rasterize. It takes no click: the row under it does.
    final class RowBand: NSView {
        /// The version of what the band shows; an image drawn for an older one is let go.
        let ticket = BandTicket()

        /// The layer the image goes in, as large as the band.
        private let imageLayer = CALayer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
            // The image covers the part of the band the row reaches, from its top: a row shorter
            // than a band draws no more than itself.
            imageLayer.contentsGravity = .top
            imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            layer?.addSublayer(imageLayer)
        }

        override func layout() {
            super.layout()
            imageLayer.frame = bounds
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            imageLayer.frame = bounds
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        deinit {
            // A band let go, as a conversation closes, lets go of the drawings still to come.
            ticket.advance()
        }

        override var isFlipped: Bool { true }
        override var isOpaque: Bool { false }
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {}

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Whether the band shows an image.
        var hasImage: Bool { imageLayer.contents != nil }

        /// The height, from the top of the band, the image it shows covers.
        var shownHeight: CGFloat {
            guard let image else { return 0 }
            return CGFloat(image.height) / imageLayer.contentsScale
        }

        /// Shows an image drawn at a scale, its first row of pixels at the top of the band.
        func show(_ image: CGImage, scale: CGFloat) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.frame = bounds
            // The layers of a flipped view flip what they show: the image layer flips it back.
            if imageLayer.contentsAreFlipped() { imageLayer.isGeometryFlipped.toggle() }
            imageLayer.contentsScale = scale
            imageLayer.contents = image
            CATransaction.commit()
        }

        /// Lets go of the image.
        func clear() {
            ticket.advance()
            imageLayer.contents = nil
        }

        /// The image the band shows, for the tests.
        var image: CGImage? {
            guard let contents = imageLayer.contents else { return nil }
            return (contents as! CGImage)  // swiftlint:disable:this force_cast
        }
    }

    /// BandTicket counts the versions of what a band shows, read by the threads that draw it: a
    /// drawing done for an older version is let go, unless the versions after it are a progression
    /// of the same row, as a resize makes, which shows the latest drawing done meanwhile.
    final class BandTicket: Sendable {
        private struct Versions {
            /// The latest version asked for.
            var latest = 0
            /// The oldest version whose drawing may still show: the latest one that is not a
            /// progression.
            var floor = 0
            /// The version of the image shown.
            var shown = 0
        }

        private let versions = Mutex(Versions())

        /// A new version; the drawings of the older ones are let go, but when it is a progression
        /// of the ones before, which show meanwhile.
        @discardableResult
        func advance(isProgression: Bool = false) -> Int {
            versions.withLock {
                $0.latest += 1
                if !isProgression { $0.floor = $0.latest }
                return $0.latest
            }
        }

        /// Whether a version is still the latest.
        func isCurrent(_ candidate: Int) -> Bool {
            versions.withLock { $0.latest == candidate }
        }

        /// Whether the drawing of a version shows, newer than the image shown and not let go, which
        /// it then counts as shown.
        func takes(_ candidate: Int) -> Bool {
            versions.withLock {
                guard candidate >= $0.floor, candidate > $0.shown else { return false }
                $0.shown = candidate
                return true
            }
        }
    }

    /// BandRenderer draws the images of the bands on a few threads, the latest version of each band
    /// alone.
    enum BandRenderer {
        private static let queue: OperationQueue = {
            let queue = OperationQueue()
            queue.name = "Transcript bands"
            queue.qualityOfService = .userInteractive
            queue.maxConcurrentOperationCount = 2
            return queue
        }()

        /// Draws the image of a band on a thread of its own, then shows it on the main thread if the
        /// band still wants it. A progression of the row, as a new width, lets the drawings of the
        /// versions before it show as they come, so a band that gets one each frame still shows
        /// the latest drawn rather than wait for one to be drawn within a frame.
        @MainActor
        static func render(
            _ paint: RowPaint, in frame: CGRect, for band: RowBand, priority: Operation.QueuePriority,
            isProgression: Bool = false
        ) {
            let ticket = band.ticket
            let version = ticket.advance(isProgression: isProgression)
            let operation = BlockOperation { [weak band] in
                guard ticket.isCurrent(version), let image = RowPainter.image(of: paint, in: frame) else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard ticket.takes(version) else { return }
                        band?.show(image, scale: paint.scale)
                    }
                }
            }
            operation.queuePriority = priority
            queue.addOperation(operation)
        }

        /// Draws the image of a band on the spot, for a band in view that shows nothing yet.
        @MainActor
        static func renderNow(_ paint: RowPaint, in frame: CGRect, for band: RowBand) {
            let version = band.ticket.advance()
            guard let image = RowPainter.image(of: paint, in: frame), band.ticket.takes(version) else { return }
            band.show(image, scale: paint.scale)
        }

        /// Waits until the drawings asked so far have ended and the bands that still want them show
        /// them, for the tests: they check a band once drawn, however long a busy machine takes.
        @MainActor
        static func drawingsLanded() async {
            await withCheckedContinuation { continuation in
                // Each drawing before the barrier handed its image to the main queue before it ended.
                queue.addBarrierBlock { DispatchQueue.main.async { continuation.resume() } }
            }
        }
    }

    /// SymbolImages keeps the images of the symbols the rows draw, by symbol, point size and color,
    /// for every thread that draws a band: a size of icon takes another point size at each zoom.
    enum SymbolImages {
        private struct Key: Hashable {
            let symbol: Symbol
            let points: CGFloat
            let color: NativeColor
        }

        private nonisolated(unsafe) static var images: [Key: NSImage] = [:]
        private static let lock = NSLock()

        static func image(_ symbol: Symbol, size: IconSize, color: NativeColor) -> NSImage? {
            let key = Key(symbol: symbol, points: size.points, color: color)
            lock.lock()
            defer { lock.unlock() }
            if let image = images[key] { return image }
            let configuration = NSImage.SymbolConfiguration(pointSize: key.points, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color.nsColor]))
            let image = NSImage(systemSymbolName: symbol.rawValue, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
            images[key] = image
            return image
        }
    }
#endif
