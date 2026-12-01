#if os(macOS)
    import AppKit

    /// RowCanvas draws a row of the conversation from its layout into its layer, once: scrolling
    /// moves the layer on the render server and redraws nothing. The pointer over it shows the fill
    /// of what it would click and the actions of the row; a click runs the action under it, or
    /// opens the link of the text under it.
    public final class RowCanvas: NSView {
        /// The layout drawn; the row draws again when it changes.
        public var rowLayout = RowLayout.empty(width: 0) {
            didSet {
                hovered = nil
                invalidate(from: oldValue)
                needsLayout = true
                updateToolTips()
            }
        }

        /// The version of the layout drawn, which its owner compares before giving it another.
        public var layoutVersion = -1

        /// The range selected in each selectable text of the row, by the order of the text.
        public var selectedRanges: [Int: NSRange] = [:] {
            didSet { if selectedRanges != oldValue { redraw(nil) } }
        }

        /// Marks for drawing what changed from the layout drawn before: the text being written
        /// redraws from the block it lands in down, not the whole message.
        private func invalidate(from old: RowLayout) {
            guard let top = Self.changedTop(from: old, to: rowLayout) else { return }
            guard top > -.greatestFiniteMagnitude else { return redraw(nil) }
            // Down to the bottom of the bands, not of the row: a row still at the height estimated
            // for it takes its layout before it grows to its height, and the bands keep their frame
            // as it grows, so nothing would draw the text below that estimate.
            let origin = contentOrigin
            redraw(CGRect(x: 0, y: origin.y + max(top, 0), width: bounds.width, height: .greatestFiniteMagnitude))
        }

        /// The top of the part of a row that changed between two layouts, in the coordinates of the
        /// layout, nil when nothing did and -greatestFiniteMagnitude when all of it did: what the
        /// row draws again. Items draw in their order, not from the top down, so every item from
        /// the first that differs on counts, wherever it stands: the marker of a list item, laid
        /// out after the content of the item, changes above that content.
        static func changedTop(from old: RowLayout, to new: RowLayout) -> CGFloat? {
            guard old.width == new.width, old.hoverItems.count == new.hoverItems.count,
                zip(old.hoverItems, new.hoverItems).allSatisfy({ $0.isSame(as: $1) })
            else { return -.greatestFiniteMagnitude }
            let common = min(old.items.count, new.items.count)
            let first = (0..<common).first { !old.items[$0].isSame(as: new.items[$0]) } ?? common
            guard first < max(old.items.count, new.items.count) || old.height != new.height else { return nil }
            let changed = old.items.dropFirst(first) + new.items.dropFirst(first)
            return changed.map(\.frame.minY).min() ?? min(old.height, new.height)
        }

        /// The height of a band: a tall row draws into several layers, so the text being written
        /// redraws, and the render server copies, the band it lands in rather than the whole row.
        static let bandHeight: CGFloat = 512

        /// The bands in use, by their order from the top of the row.
        private var bands: [Int: RowBand] = [:]

        /// The part of the row the conversation keeps drawn, in the coordinates of the row: the view
        /// and a screen around it. A tall row draws its bands there alone.
        public var reach: CGRect = .infinite {
            didSet { if reach != oldValue { layoutBands() } }
        }

        /// Marks a part of the row for drawing, all of it when nil.
        private func redraw(_ rect: CGRect?) {
            for band in bands.values {
                if let rect {
                    let local = rect.intersection(band.frame)
                    if !local.isNull, !local.isEmpty {
                        band.setNeedsDisplay(local.offsetBy(dx: -band.frame.minX, dy: -band.frame.minY))
                    }
                } else {
                    band.needsDisplay = true
                }
            }
        }

        /// The orders of the bands crossing a rectangle of the row.
        private func bandOrders(in rect: CGRect) -> Range<Int> {
            let visible = rect.intersection(bounds)
            guard !visible.isNull, visible.height > 0 else { return 0..<0 }
            let first = Int(floor(visible.minY / Self.bandHeight))
            let last = Int(ceil(visible.maxY / Self.bandHeight))
            return first..<max(last, first + 1)
        }

        /// Puts a band, as wide as the layout, on each slice of the row within its reach, under
        /// everything else it holds, and lets go of the others.
        private func layoutBands() {
            let wanted = bandOrders(in: reach)
            for (order, band) in bands where !wanted.contains(order) {
                band.removeFromSuperview()
                bands[order] = nil
            }
            let origin = contentOrigin
            for order in wanted {
                // Every band is as tall as the others, the last one too: a canvas taken by a row of
                // another height keeps the backing of its bands rather than making new ones.
                let frame = CGRect(
                    x: origin.x, y: CGFloat(order) * Self.bandHeight, width: rowLayout.width, height: Self.bandHeight)
                let band: RowBand
                if let existing = bands[order] {
                    band = existing
                } else {
                    band = RowBand(canvas: self)
                    addSubview(band, positioned: .below, relativeTo: nil)
                    bands[order] = band
                    band.needsDisplay = true
                }
                if band.frame != frame {
                    band.frame = frame
                    band.needsDisplay = true
                }
            }
        }

        /// The views of their own the row holds in its slots.
        public var hostedViews: [NSView] {
            subviews.filter { !($0 is RowBand) }
        }

        /// What a click on an action of the row does.
        public var onAction: ((RowAction) -> Void)?
        /// What opening a link of the row does, from VoiceOver; a click on a link goes to the
        /// conversation, which tells it from a selection.
        public var onLink: ((URL) -> Void)?

        var isHovered = false {
            didSet {
                // Only the actions the pointer shows draw again, and only in a row that has some.
                guard isHovered != oldValue, !rowLayout.hoverItems.isEmpty else { return }
                for item in rowLayout.hoverItems { redraw(inLayout: item.frame) }
            }
        }
        var hovered: Int? {
            didSet {
                guard hovered != oldValue else { return }
                for index in [oldValue, hovered].compactMap({ $0 }) where rowLayout.hits.indices.contains(index) {
                    if rowLayout.hits[index].hoverFill != nil { redraw(inLayout: rowLayout.hits[index].frame) }
                }
            }
        }

        /// Marks for drawing a rectangle given in the coordinates of the layout.
        private func redraw(inLayout rect: CGRect) {
            let origin = contentOrigin
            redraw(rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -1, dy: -1))
        }

        /// Gives the actions that say what they do under the pointer their tooltip.
        private func updateToolTips() {
            removeAllToolTips()
            let origin = contentOrigin
            for hit in rowLayout.hits {
                guard let help = hit.help else { continue }
                addToolTip(hit.frame.offsetBy(dx: origin.x, dy: origin.y), owner: help as NSString, userData: nil)
            }
        }
        var pressed: Int?
        private var spinners: [CAShapeLayer] = []

        public override init(frame: CGRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        public override var isFlipped: Bool { true }
        public override var isOpaque: Bool { false }

        /// Where the layout starts in the row: centered in a row wider than it.
        public var contentOrigin: CGPoint {
            CGPoint(x: max(0, ((bounds.width - rowLayout.width) / 2).rounded(.down)), y: 0)
        }

        public override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            redraw(nil)
            needsLayout = true
        }

        public override func layout() {
            super.layout()
            layoutBands()
            layoutSpinners()
        }

        public override func resizeSubviews(withOldSize oldSize: NSSize) {
            super.resizeSubviews(withOldSize: oldSize)
            layoutBands()
            if oldSize.width != bounds.width {
                redraw(nil)
                updateToolTips()
            }
            layoutSpinners()
        }

        /// Whether the row holds its drawing over a rectangle of it, in bands of its own: what a
        /// test checks of a row in view.
        public func isDrawn(in rect: CGRect) -> Bool {
            let orders = bandOrders(in: rect)
            return orders.allSatisfy { order in
                guard let band = bands[order] else { return false }
                return band.superview === self && band.layer?.contents != nil
            }
        }

        /// The number of bands the row holds.
        public var bandCount: Int { bands.count }

        /// Places a turning ring on each spinner of the layout: a layer the render server animates,
        /// so a running tool costs the main thread nothing while it turns.
        private func layoutSpinners() {
            let frames = rowLayout.items.compactMap { item -> (CGRect, NativeColor)? in
                if case .spinner(let rect, let color) = item { (rect, color) } else { nil }
            }
            while spinners.count > frames.count { spinners.removeLast().removeFromSuperlayer() }
            while spinners.count < frames.count {
                let ring = CAShapeLayer()
                ring.fillColor = nil
                ring.lineCap = .round
                ring.strokeEnd = 0.72
                let turn = CABasicAnimation(keyPath: "transform.rotation.z")
                turn.fromValue = 0
                turn.toValue = -2 * CGFloat.pi
                turn.duration = Motion.rotationPeriod
                turn.repeatCount = .infinity
                ring.add(turn, forKey: "turn")
                ring.zPosition = 1
                layer?.addSublayer(ring)
                spinners.append(ring)
            }
            let origin = contentOrigin
            for (ring, (rect, color)) in zip(spinners, frames) {
                let side = min(rect.width, rect.height)
                let line = side / 7
                ring.frame = CGRect(
                    x: origin.x + rect.midX - side / 2, y: origin.y + rect.midY - side / 2, width: side, height: side)
                ring.lineWidth = line
                ring.path = CGPath(
                    ellipseIn: CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: line, dy: line), transform: nil
                )
                effectiveAppearance.performAsCurrentDrawingAppearance { ring.strokeColor = color.nsColor.cgColor }
            }
        }

        /// Draws the part of the row in a rectangle of the row, for the band that holds it.
        func drawContent(_ dirtyRect: CGRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let origin = contentOrigin
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y)
            let dirty = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y)
            if let hovered, rowLayout.hits.indices.contains(hovered), let fill = rowLayout.hits[hovered].hoverFill {
                let hit = rowLayout.hits[hovered]
                Self.fill(hit.frame, radius: hit.radius, color: fill.nsColor)
            }
            var order = 0
            for item in rowLayout.items {
                if case .text(let block, let point, let clip) = item, block.isSelectable {
                    if let range = selectedRanges[order], range.length > 0 {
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
            if isHovered {
                for item in rowLayout.hoverItems { Self.draw(item, in: context, dirty: dirty) }
            }
            context.restoreGState()
        }

        /// Runs an action of the row: a copy writes its text to the pasteboard first.
        public func perform(_ action: RowAction) {
            if case .copy(let text, _) = action {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            onAction?(action)
        }

        /// The point of an event in the coordinates of the layout.
        func point(of event: NSEvent) -> CGPoint {
            let local = convert(event.locationInWindow, from: nil)
            let origin = contentOrigin
            return CGPoint(x: local.x - origin.x, y: local.y - origin.y)
        }

        /// The action under a point of the layout.
        public func hit(at point: CGPoint) -> Int? {
            rowLayout.hits.indices.last { index in
                let hit = rowLayout.hits[index]
                return hit.frame.contains(point) && (!hit.onlyWhileHovered || isHovered)
            }
        }

        /// The link of the text under a point of the layout.
        public func link(at point: CGPoint) -> URL? {
            for (block, origin) in rowLayout.texts {
                let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
                if let url = block.link(at: local) { return url }
            }
            return nil
        }
    }

#endif
