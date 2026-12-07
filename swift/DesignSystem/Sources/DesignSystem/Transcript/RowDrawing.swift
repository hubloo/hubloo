#if os(macOS)
    import AppKit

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
        /// Whether a spinner is drawn, as a still frame of its ring: in a snapshot, which no layer
        /// turns over. The conversation leaves it to the ring `RowOverlays` turns over its band.
        var drawsSpinners = false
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
            var hover = paint.hovered.flatMap { layout.hits.indices.contains($0) ? layout.hits[$0] : nil }
            if hover?.hoverFill == nil { hover = nil }
            var order = 0
            for item in layout.items {
                if let hit = hover, !Self.isUnderHover(item, of: hit.frame) {
                    Self.fillHover(of: hit)
                    hover = nil
                }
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
                if paint.drawsSpinners, case .spinner(let rect, let color) = item, rect.intersects(dirty) {
                    SpinnerRing.draw(in: rect, color: color.nsColor, context: context)
                } else {
                    Self.draw(item, in: context, dirty: dirty)
                }
            }
            if let hit = hover { Self.fillHover(of: hit) }
            if paint.isHovered {
                for item in layout.hoverItems { Self.draw(item, in: context, dirty: dirty) }
            }
            context.restoreGState()
        }

        /// Whether an item goes under the fill a hit takes under the pointer: a fill holding the whole
        /// hit, the surface it stands on, as the grey group of a card or a well, which would hide it;
        /// or an item apart from the hit, which it does not touch. Every other item, the text and the
        /// symbols of the hit among them, goes over it: a hit on no surface lights up under all the
        /// items of its row.
        private static func isUnderHover(_ item: DrawItem, of frame: CGRect) -> Bool {
            if case .fill(let rect, _, _) = item { return rect.contains(frame) || !rect.intersects(frame) }
            return !item.frame.intersects(frame)
        }

        /// Fills the place of a hit under the pointer with its hover fill.
        private static func fillHover(of hit: RowHit) {
            guard let color = hit.hoverFill else { return }
            fill(hit.frame, radius: hit.radius, color: color.nsColor)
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
                draw(image, centeredIn: rect, rotation: rotation, context: context)
            case .spinner, .clock:
                return
            case .image(let image, let rect, let radius, let fit):
                guard rect.intersects(dirty) else { return }
                draw(image, in: rect, radius: radius, fit: fit, context: context)
            case .stroke(let path, let color, let width, let dash):
                guard item.frame.intersects(dirty) else { return }
                stroke(path.path, color: color.nsColor, width: width, dash: dash, context: context)
            case .fade(let rect, let color):
                guard rect.intersects(dirty) else { return }
                let resolved = color.nsColor
                NSGradient(starting: resolved.withAlphaComponent(0), ending: resolved)?.draw(in: rect, angle: 90)
            }
        }

        /// Draws the image of a symbol centered in a rectangle, turned by an angle in degrees.
        static func draw(_ image: NSImage, centeredIn rect: CGRect, rotation: CGFloat, context: CGContext) {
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
                    fraction: 1, respectFlipped: true, hints: nil)
                context.restoreGState()
            }
        }

        /// Draws an image in a rectangle, filling it cropped to it or fitting it whole, the corners of
        /// what shows rounded.
        static func draw(_ image: RowImage, in rect: CGRect, radius: CGFloat, fit: ImageFit, context: CGContext) {
            context.saveGState()
            let drawn = fit == .fill ? image.filling(rect) : image.fitting(rect)
            let shown = fit == .fill ? rect : drawn
            NSBezierPath(roundedRect: shown, xRadius: radius, yRadius: radius).addClip()
            // The row is drawn flipped, y growing down: the image is flipped back about its frame.
            context.translateBy(x: 0, y: drawn.minY + drawn.maxY)
            context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .high
            context.draw(image.image, in: drawn)
            context.restoreGState()
        }

        /// Strokes a path, its joins rounded, dashed when dash holds lengths.
        static func stroke(_ path: CGPath, color: NSColor, width: CGFloat, dash: [CGFloat], context: CGContext) {
            context.saveGState()
            color.setStroke()
            context.setLineWidth(width)
            context.setLineJoin(.round)
            context.setLineDash(phase: 0, lengths: dash)
            context.addPath(path)
            context.strokePath()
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

    /// SpinnerRing is the ring of a spinner: an open circle inset by its line, a seventh of its side.
    /// `RowOverlays` turns it on a layer over the conversation; a snapshot draws it still.
    enum SpinnerRing {
        /// The share of the circle the ring draws.
        static let share: CGFloat = 0.72

        /// The width of the line of a ring side points wide.
        static func lineWidth(side: CGFloat) -> CGFloat {
            side / 7
        }

        /// Draws the ring of a spinner centered in rect, still, as it stands before it turns.
        static func draw(in rect: CGRect, color: NSColor, context: CGContext) {
            let side = min(rect.width, rect.height)
            let line = lineWidth(side: side)
            guard side / 2 > line else { return }
            context.saveGState()
            color.setStroke()
            context.setLineWidth(line)
            context.setLineCap(.round)
            context.addArc(
                center: CGPoint(x: rect.midX, y: rect.midY), radius: side / 2 - line, startAngle: 0,
                endAngle: share * 2 * .pi, clockwise: false)
            context.strokePath()
            context.restoreGState()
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
