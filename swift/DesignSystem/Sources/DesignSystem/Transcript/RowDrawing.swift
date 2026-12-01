#if os(macOS)
    import AppKit

    extension RowCanvas {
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
            case .fade(let rect, let color):
                guard rect.intersects(dirty) else { return }
                let resolved = color.nsColor
                NSGradient(starting: resolved.withAlphaComponent(0), ending: resolved)?.draw(in: rect, angle: 90)
            }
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

    /// RowBand is a slice of a row with a layer of its own, which draws the part of the row it
    /// covers. It takes no click: the row under it does.
    final class RowBand: NSView {
        private weak var canvas: RowCanvas?

        init(canvas: RowCanvas) {
            self.canvas = canvas
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            // The band records its drawing, which the render server's threads draw: a band coming
            // into reach costs the main thread the recording alone.
            layer?.drawsAsynchronously = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override var isFlipped: Bool { true }
        override var isOpaque: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// The part of the band marked for drawing since it last drew, for the tests.
        private(set) var marked = CGRect.null

        override func setNeedsDisplay(_ invalidRect: NSRect) {
            marked = marked.union(invalidRect)
            super.setNeedsDisplay(invalidRect)
        }

        override func draw(_ dirtyRect: NSRect) {
            marked = .null
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.translateBy(x: -frame.minX, y: -frame.minY)
            canvas?.drawContent(dirtyRect.offsetBy(dx: frame.minX, dy: frame.minY))
            context.restoreGState()
        }
    }

    /// SymbolImages keeps the images of the symbols the rows draw, by symbol, size and color.
    @MainActor
    enum SymbolImages {
        private struct Key: Hashable {
            let symbol: Symbol
            let size: IconSize
            let color: NativeColor
        }

        private static var images: [Key: NSImage] = [:]

        static func image(_ symbol: Symbol, size: IconSize, color: NativeColor) -> NSImage? {
            let key = Key(symbol: symbol, size: size, color: color)
            if let image = images[key] { return image }
            let configuration = NSImage.SymbolConfiguration(pointSize: size.points, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color.nsColor]))
            let image = NSImage(systemSymbolName: symbol.rawValue, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
            images[key] = image
            return image
        }
    }
#endif
