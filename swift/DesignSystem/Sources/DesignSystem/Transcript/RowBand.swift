#if os(macOS)
    import AppKit
    import Synchronization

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
            // The layer of a flipped view shows what it holds the other way up, as the view draws,
            // from the top down: the image layer turns it back, once. Read from the layers above it
            // as each image comes, the turn would follow a geometry AppKit settles only as the
            // window next displays, as for a band that went through no width.
            imageLayer.isGeometryFlipped = true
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

        /// The layout the image the band shows was drawn from, nil without an image: what a test
        /// compares with the layout of the row.
        private(set) var shownLayout: RowLayout?

        /// Shows an image drawn at a scale from a layout, its first row of pixels at the top of the
        /// band.
        func show(_ image: CGImage, scale: CGFloat, from layout: RowLayout) {
            shownLayout = layout
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.frame = bounds
            imageLayer.contentsScale = scale
            imageLayer.contents = image
            CATransaction.commit()
        }

        /// Lets go of the image.
        func clear() {
            ticket.advance()
            imageLayer.contents = nil
            shownLayout = nil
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
                        band?.show(image, scale: paint.scale, from: paint.layout)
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
            band.show(image, scale: paint.scale, from: paint.layout)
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
#endif
