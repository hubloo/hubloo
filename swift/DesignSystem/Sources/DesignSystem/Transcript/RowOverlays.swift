#if os(macOS)
    import AppKit

    /// RowOverlays is what a row shows over its bands, each on a layer of its own, so the row draws
    /// none of its bands for it: the spinners, which the render server turns, and the clocks, a
    /// label of a few characters written about once a second while the row is in a window.
    @MainActor
    final class RowOverlays {
        /// A spinner of the layout: where it turns and in which color.
        private struct Spinner {
            let frame: CGRect
            let color: NativeColor
        }

        /// A clock of the layout, where it stands and in which color.
        private struct Clock {
            let clock: RunningClock
            let frame: CGRect
            let color: NativeColor
        }

        /// The row the overlays stand in.
        private unowned let host: RowCanvas
        /// The time the clocks read: the clock of the Mac, which a test replaces.
        var now: () -> Date = { .now }
        /// The spinners and the clocks of the layout, in their order, read once per layout rather
        /// than at each pass of the row.
        private var spinners: [Spinner] = []
        private var clocks: [Clock] = []
        private var rings: [CAShapeLayer] = []
        private var labels: [CALayer] = []
        /// The label each clock shows, by its index.
        private var shown: [Int: String] = [:]
        private var timer: Timer?
        /// The zoom of the layout, which the clocks are written at.
        private var zoom = Zoom.actualSize

        init(host: RowCanvas) {
            self.host = host
        }

        /// The labels the clocks show, in their order, those not shown yet left out: what a test
        /// reads.
        var clockLabels: [String] {
            labels.indices.compactMap { index in
                labels[index].contents == nil ? nil : shown[index] ?? "unknown"
            }
        }

        /// When the clocks write themselves again, nil while none counts: what a test reads.
        var nextTick: Date? { timer?.fireDate }

        /// Takes the spinners and the clocks of a new layout; each clock draws again, at the zoom of
        /// that layout.
        func take(_ layout: RowLayout) {
            spinners = []
            clocks = []
            for item in layout.items {
                switch item {
                case .spinner(let frame, let color): spinners.append(Spinner(frame: frame, color: color))
                case .clock(let clock, let frame, let color):
                    clocks.append(Clock(clock: clock, frame: frame, color: color))
                default: continue
                }
            }
            zoom = layout.zoom
            eraseClocks()
        }

        /// Places the overlays, the layout starting at origin in the row, then writes the clocks.
        func layout(origin: CGPoint) {
            layoutSpinners(origin: origin)
            layoutClocks(origin: origin)
        }

        /// Writes every clock again, as the appearance or the screen of the row changes.
        func redrawClocks() {
            eraseClocks()
            tick()
        }

        /// Lets go of what every clock shows, written for another clock of the layout before, or in
        /// another appearance: a layer shows nothing until it is written again.
        private func eraseClocks() {
            shown.removeAll()
            // A transaction of its own only where a clock shows something: the rows take layouts by
            // the hundred, and a transaction committed out of another sends the layers on.
            guard labels.contains(where: { $0.contents != nil }) else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for label in labels { label.contents = nil }
            CATransaction.commit()
        }

        /// Places a turning ring on each spinner of the layout: a layer the render server animates,
        /// so a running tool costs the main thread nothing while it turns.
        private func layoutSpinners(origin: CGPoint) {
            while rings.count > spinners.count { rings.removeLast().removeFromSuperlayer() }
            while rings.count < spinners.count {
                let ring = CAShapeLayer()
                ring.fillColor = nil
                ring.lineCap = .round
                ring.strokeEnd = SpinnerRing.share
                let turn = CABasicAnimation(keyPath: "transform.rotation.z")
                turn.fromValue = 0
                turn.toValue = -2 * CGFloat.pi
                turn.duration = Motion.rotationPeriod
                turn.repeatCount = .infinity
                ring.add(turn, forKey: "turn")
                ring.zPosition = 1
                host.layer?.addSublayer(ring)
                rings.append(ring)
            }
            for (ring, spinner) in zip(rings, spinners) {
                let rect = spinner.frame
                let side = min(rect.width, rect.height)
                let line = SpinnerRing.lineWidth(side: side)
                ring.frame = CGRect(
                    x: origin.x + rect.midX - side / 2, y: origin.y + rect.midY - side / 2, width: side, height: side)
                ring.lineWidth = line
                ring.path = CGPath(
                    ellipseIn: CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: line, dy: line), transform: nil
                )
                host.effectiveAppearance.performAsCurrentDrawingAppearance {
                    ring.strokeColor = spinner.color.nsColor.cgColor
                }
            }
        }

        /// Places a layer on each clock of the layout, then writes them.
        private func layoutClocks(origin: CGPoint) {
            guard !clocks.isEmpty || !labels.isEmpty else { return }
            while labels.count > clocks.count {
                labels.removeLast().removeFromSuperlayer()
                shown[labels.count] = nil
            }
            while labels.count < clocks.count {
                let label = CALayer()
                // At the left of its room, centred in its height, the room cutting a label wider than it.
                label.contentsGravity = .left
                label.masksToBounds = true
                // The layer of a flipped view shows what it holds the other way up, as the view
                // draws, from the top down: the label turns it back once, as a band does.
                label.isGeometryFlipped = true
                label.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
                label.zPosition = 1
                host.layer?.addSublayer(label)
                labels.append(label)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (label, clock) in zip(labels, clocks) {
                label.frame = clock.frame.offsetBy(dx: origin.x, dy: origin.y)
            }
            CATransaction.commit()
            tick()
        }

        /// Writes each clock as it reads now, and asks to write them again when the first of them
        /// changes: about once a second while one runs, never for a row out of a window.
        func tick() {
            timer?.invalidate()
            timer = nil
            guard !clocks.isEmpty, clocks.count == labels.count, let window = host.window else { return }
            let now = now()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, (layer, clock)) in zip(labels, clocks).enumerated() {
                let label = clock.clock.label(at: now)
                guard label != shown[index] else { continue }
                shown[index] = label
                guard let label, let image = image(of: label, color: clock.color, in: window) else {
                    layer.contents = nil
                    continue
                }
                layer.contentsScale = window.backingScaleFactor
                layer.contents = image
            }
            CATransaction.commit()
            guard let next = clocks.map({ $0.clock.nextChange(after: now) }).min() else { return }
            let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            // A tenth of a second late at most, which the Mac may use to wake once for several
            // timers; the clocks count on while the reader scrolls, as the spinners turn.
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        /// The image of the label of a clock, drawn as the bands draw the texts of the row, at the
        /// zoom of its layout.
        private func image(of label: String, color: NativeColor, in window: NSWindow) -> CGImage? {
            let block = Zoom.with(zoom) { ConversationLayouts.clockBlock(label, color: color) }
            let frame = CGRect(origin: .zero, size: block.size)
            let paint = RowPaint(
                layout: RowLayout(
                    width: frame.width, height: frame.height, items: [.text(block, origin: .zero, clip: nil)],
                    zoom: zoom),
                origin: .zero, hovered: nil, isHovered: false, selectedRanges: [:],
                appearance: host.effectiveAppearance, scale: window.backingScaleFactor,
                colorSpace: window.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)
                    ?? CGColorSpaceCreateDeviceRGB())
            return RowPainter.image(of: paint, in: frame)
        }
    }
#endif
