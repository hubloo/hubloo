#if os(macOS)
    import AppKit

    /// RowCanvas shows a row of the conversation from its layout, in bands whose images are drawn
    /// away from the main thread: scrolling moves the layers on the render server and draws nothing
    /// on the main thread. The pointer over it shows the fill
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
            // The bands take the width of the layout, which draws each of them again.
            guard old.width == rowLayout.width else { return layoutBands(now: old.zoom != rowLayout.zoom) }
            guard top > -.greatestFiniteMagnitude else { return redraw(nil) }
            // From a little above the change, where its ink may reach, down to the bottom of the
            // bands, not of the row: a row still at the height estimated for it may take its layout
            // before it grows to its height, and the bands keep their frame as it grows, so nothing
            // would draw the text below that estimate.
            let origin = contentOrigin
            let from = origin.y + max(top - Self.inkOverhang, 0)
            redraw(
                CGRect(x: 0, y: from, width: bounds.width, height: .greatestFiniteMagnitude),
                now: Self.moves(from: old, to: rowLayout))
        }

        /// How far above the frame of an item its ink may reach, as an emoji or stacked diacritics
        /// do: a change draws again from that far above it.
        static var inkOverhang: CGFloat { Spacing.s }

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

        /// Whether a new layout shows an item of the old one at another height, as a change of
        /// reading size or a fold does, rather than only growing the end of the row, as the text
        /// being written does: the old image of a band in view would show the row at a wrong place,
        /// not merely late, so the band draws on the spot.
        static func moves(from old: RowLayout, to new: RowLayout) -> Bool {
            zip(old.items, new.items).contains { $0.frame.minY != $1.frame.minY }
        }

        /// The height of a band: a tall row draws into several layers, so the text being written
        /// redraws, and the render server copies, the band it lands in rather than the whole row.
        static let bandHeight: CGFloat = 512

        /// The bands in use, by their order from the top of the row.
        private(set) var bands: [Int: RowBand] = [:]

        /// The part of the row the conversation keeps drawn, in the coordinates of the row: the view
        /// and a screen around it. A tall row draws its bands there alone.
        public var reach: CGRect = .infinite {
            didSet { if reach != oldValue { layoutBands() } }
        }

        /// The part of the row in view, in the coordinates of the row: a band in view that shows
        /// nothing yet is drawn on the spot rather than wait for its image.
        public var inView: CGRect = .zero {
            didSet {
                guard inView != oldValue else { return }
                for band in bands.values where !band.hasImage && band.frame.intersects(inView) {
                    render(band, now: true)
                }
            }
        }

        /// Draws again the bands crossing a part of the row, all of them when nil; those in view on
        /// the spot when now is set.
        private func redraw(_ rect: CGRect?, now: Bool = false) {
            for band in bands.values {
                if let rect {
                    let local = rect.intersection(band.frame)
                    guard !local.isNull, !local.isEmpty else { continue }
                }
                render(band, now: now)
            }
        }

        /// Draws the image of a band: on the spot for a band in view that shows nothing, or when now
        /// is set; away from the main thread otherwise, the band showing its image until the new one
        /// comes, and before the bands out of view. A progression of the row shows the drawings of
        /// the versions before it as they come.
        private func render(_ band: RowBand, now: Bool, isProgression: Bool = false) {
            guard band.frame.width > 0, !rowLayout.items.isEmpty else {
                band.clear()
                return
            }
            let paint = RowPaint(
                layout: rowLayout, origin: contentOrigin, hovered: hovered, isHovered: isHovered,
                selectedRanges: selectedRanges, appearance: effectiveAppearance,
                scale: window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2,
                colorSpace: window?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)
                    ?? CGColorSpaceCreateDeviceRGB())
            // The part of the band the layout reaches: a short row, or the last band of a tall one,
            // draws no more than its layout. The layout, not the row: a row may take its height
            // after its layout.
            var drawn = band.frame
            drawn.size.height = max(min(drawn.height, layoutBottom - drawn.minY), 1)
            let inView = band.frame.intersects(self.inView)
            if inView && (now || !band.hasImage) {
                BandRenderer.renderNow(paint, in: drawn, for: band)
            } else {
                BandRenderer.render(
                    paint, in: drawn, for: band, priority: inView ? .veryHigh : .normal, isProgression: isProgression)
            }
        }

        /// The bottom of the layout, in the coordinates of the row.
        private var layoutBottom: CGFloat { contentOrigin.y + rowLayout.height }

        /// The height of a band its drawing must cover, from its top: down to the bottom of the
        /// layout, or of the band.
        private func neededExtent(of band: RowBand) -> CGFloat {
            max(min(band.frame.maxY, layoutBottom) - band.frame.minY, 0)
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
        /// everything else it holds, and lets go of the others. A band in view of a row laid out at a
        /// new zoom draws on the spot when now is set: a zoom comes once, not frame after frame, and
        /// its image at the zoom before would show the text at another size.
        ///
        /// A row without a layout, as a canvas taken back from its row, holds no band. AppKit
        /// changes the geometry of the layer of a view that goes through no width, and settles it
        /// only as the window next displays: a band shown in between, as one in view of a row a
        /// jump brings, would show its image from the bottom of the band, below the row.
        private func layoutBands(now: Bool = false) {
            let wanted = rowLayout.width > 0 ? bandOrders(in: reach) : 0..<0
            for (order, band) in bands where !wanted.contains(order) {
                band.clear()
                band.removeFromSuperview()
                bands[order] = nil
            }
            let origin = contentOrigin
            for order in wanted {
                // Every band is as tall as the others, the last one too: a canvas taken by a row of
                // another height keeps the backing of its bands rather than making new ones.
                let frame = CGRect(
                    x: origin.x, y: CGFloat(order) * Self.bandHeight, width: rowLayout.width, height: Self.bandHeight)
                if let band = bands[order] {
                    guard band.frame != frame else { continue }
                    let resized = band.frame.size != frame.size
                    band.frame = frame
                    // A band that only moves, as a row centered in a wider one does as the window
                    // resizes, shows the same image. One of another width, its row laid out at a
                    // new width, draws again away from the main thread, as the bands in view first:
                    // a resize brings a new width frame after frame, which drawing every band in
                    // view on the spot would not keep up with. Its image shows meanwhile, kept at
                    // its top and centred, where the row stood at its former width, and so does
                    // each drawing of a width between them as it comes. A row grown past what that
                    // image covers, where the reader sees it, draws the band on the spot rather than
                    // show it cut.
                    if resized { render(band, now: now || leavesUncovered(band), isProgression: !now) }
                } else {
                    let band = RowBand(frame: frame)
                    addSubview(band, positioned: .below, relativeTo: nil)
                    bands[order] = band
                    render(band, now: false)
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

        public override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            redraw(nil, now: true)
        }

        public override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            redraw(nil, now: true)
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
            // The bands draw the layout whatever the height of the row: a row that grows to its
            // layout shows what they drew; one that only moves them shows it at its new place.
            if oldSize.width != bounds.width { updateToolTips() }
            layoutSpinners()
        }

        /// Whether the row shows its drawing over a rectangle of it, in bands of its own, each
        /// image covering its band down to the bottom of the layout: what a test checks of a row in
        /// view.
        public func isDrawn(in rect: CGRect) -> Bool {
            let orders = bandOrders(in: rect)
            return orders.allSatisfy { order in
                guard let band = bands[order], band.superview === self, band.hasImage else { return false }
                return band.shownHeight + 0.5 >= neededExtent(of: band)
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

        /// The link of the text under a point of the layout, where the text shows: a folded text
        /// hides its links below its fold.
        public func link(at point: CGPoint) -> URL? {
            for item in rowLayout.items {
                guard case .text(let block, let origin, _) = item, item.frame.contains(point) else { continue }
                if let url = block.link(at: CGPoint(x: point.x - origin.x, y: point.y - origin.y)) { return url }
            }
            return nil
        }
    }

    extension RowCanvas {
        /// Whether the image a band shows leaves part of the row in view without drawing: the row
        /// reaches lower in the band than the image covers.
        private func leavesUncovered(_ band: RowBand) -> Bool {
            guard band.hasImage else { return false }
            let covered = band.frame.minY + band.shownHeight
            let needed = band.frame.minY + neededExtent(of: band)
            return needed > covered + 0.5
                && inView.intersects(
                    CGRect(x: band.frame.minX, y: covered, width: band.frame.width, height: needed - covered))
        }
    }

#endif
