import QuartzCore
import SwiftUI

#if canImport(AppKit)
    import AppKit
#else
    import UIKit
#endif

/// A ring with a gap that rotates: the one moving state of the app. It turns at a steady pace and
/// never pulses, and stands still when the Mac asks to reduce the motion or the app turns its
/// animations off (`animatesMotion`).
///
/// The turn is an animation of Core Animation, played by the render server: a SwiftUI rotation
/// would evaluate the body of the view every frame, 120 times a second, for every spinner shown.
public struct Spinner: View {
    let size: IconSize
    let tint: Color?
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.animatesMotion) private var animatesMotion

    /// A spinner as large as an icon of the given size, grey unless tinted with a color of the theme.
    public init(size: IconSize = .small, tint: Color? = nil) {
        self.size = size
        self.tint = tint
    }

    public var body: some View {
        SpinnerLayer(
            ring: SpinnerRing(side: size.points), color: tint ?? theme.textSecondary,
            turns: Self.turns(reduceMotion: reduceMotion, animatesMotion: animatesMotion)
        )
        .frame(width: size.points, height: size.points)
        .accessibilityElement()
        .accessibilityLabel(ActivityStatus.working.labelResource)
    }

    /// turns tells whether a spinner turns: only while the app animates and the Mac does not ask to
    /// reduce the motion.
    static func turns(reduceMotion: Bool, animatesMotion: Bool) -> Bool {
        animatesMotion && !reduceMotion
    }
}

extension EnvironmentValues {
    /// Whether the app animates, as its Animations setting says: the spinners stand still otherwise.
    @Entry public var animatesMotion = true
}

/// SpinnerRing is the geometry of the ring of a spinner of a given side.
struct SpinnerRing: Equatable {
    /// The share of the circle the ring covers; the rest is its gap.
    static let arc: CGFloat = 0.72

    let side: CGFloat

    /// The ring thickens with its size so it keeps the weight of the symbols beside it.
    var lineWidth: CGFloat { side / 7 }

    /// The radius of the middle of the stroke: the ring keeps a margin of one line width.
    var radius: CGFloat { max(side / 2 - lineWidth, 0) }

    /// The arc of the ring, from three o'clock, clockwise as seen whichever way the y axis of the
    /// layer goes.
    func path(yUp: Bool) -> CGPath {
        let path = CGMutablePath()
        let sweep = 2 * CGFloat.pi * Self.arc
        path.addArc(
            center: CGPoint(x: side / 2, y: side / 2), radius: radius, startAngle: 0,
            endAngle: yUp ? -sweep : sweep, clockwise: yUp)
        return path
    }
}

/// SpinnerTurn adds and removes the turn of the ring of a spinner on its layer.
@MainActor
enum SpinnerTurn {
    /// The key of the turn among the animations of the layer.
    static let key = "hubloo.spinner.turn"

    /// Makes ring turn, or stand still at rest; the turn already running carries on.
    static func set(_ turns: Bool, on ring: CALayer, yUp: Bool) {
        guard turns else {
            ring.removeAnimation(forKey: key)
            return
        }
        guard ring.animation(forKey: key) == nil else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = (yUp ? -2 : 2) * CGFloat.pi
        turn.duration = Motion.rotationPeriod
        turn.repeatCount = .infinity
        turn.timingFunction = CAMediaTimingFunction(name: .linear)
        turn.isRemovedOnCompletion = false
        ring.add(turn, forKey: key)
    }

    /// Draws ring as the stroke of a spinner of the given geometry and color.
    static func draw(_ ring: CAShapeLayer, _ geometry: SpinnerRing, color: CGColor, in bounds: CGRect, yUp: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.bounds = CGRect(x: 0, y: 0, width: geometry.side, height: geometry.side)
        ring.position = CGPoint(x: bounds.midX, y: bounds.midY)
        ring.path = geometry.path(yUp: yUp)
        ring.fillColor = nil
        ring.strokeColor = color
        ring.lineWidth = geometry.lineWidth
        ring.lineCap = .round
        CATransaction.commit()
    }
}

#if canImport(AppKit)
    /// SpinnerView hosts the layer of the ring; it lets every click through to the view under it.
    final class SpinnerView: NSView {
        let ring = CAShapeLayer()
        var geometry = SpinnerRing(side: 0)
        var color: CGColor = .clear
        var turns = false {
            didSet { updateTurn() }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            // A view hosting its own layer: AppKit neither draws into it nor flips it, so its y axis
            // goes up.
            layer = CALayer()
            wantsLayer = true
            layer?.addSublayer(ring)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func layout() {
            super.layout()
            redraw()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateTurn()
        }

        /// A spinner turns only in a window: one a lazy list keeps aside costs nothing.
        private func updateTurn() {
            SpinnerTurn.set(turns && window != nil, on: ring, yUp: true)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func redraw() {
            SpinnerTurn.draw(ring, geometry, color: color, in: bounds, yUp: true)
        }
    }

    /// SpinnerLayer puts the layer of a spinner in a SwiftUI view.
    struct SpinnerLayer: NSViewRepresentable {
        let ring: SpinnerRing
        let color: Color
        let turns: Bool

        func makeNSView(context: Context) -> SpinnerView {
            SpinnerView(frame: CGRect(x: 0, y: 0, width: ring.side, height: ring.side))
        }

        func updateNSView(_ view: SpinnerView, context: Context) {
            view.geometry = ring
            view.color = color.resolve(in: context.environment).cgColor
            view.redraw()
            view.turns = turns
        }
    }
#else
    /// SpinnerView hosts the layer of the ring; it lets every touch through to the view under it.
    final class SpinnerView: UIView {
        let ring = CAShapeLayer()
        var geometry = SpinnerRing(side: 0)
        var color: CGColor = UIColor.clear.cgColor
        var turns = false {
            didSet { updateTurn() }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            layer.addSublayer(ring)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func layoutSubviews() {
            super.layoutSubviews()
            redraw()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // The system drops the animations of a layer that leaves the screen.
            updateTurn()
        }

        /// A spinner turns only in a window: one a list keeps aside costs nothing.
        private func updateTurn() {
            SpinnerTurn.set(turns && window != nil, on: ring, yUp: false)
        }

        func redraw() {
            SpinnerTurn.draw(ring, geometry, color: color, in: bounds, yUp: false)
        }
    }

    /// SpinnerLayer puts the layer of a spinner in a SwiftUI view.
    struct SpinnerLayer: UIViewRepresentable {
        let ring: SpinnerRing
        let color: Color
        let turns: Bool

        func makeUIView(context: Context) -> SpinnerView {
            SpinnerView(frame: CGRect(x: 0, y: 0, width: ring.side, height: ring.side))
        }

        func updateUIView(_ view: SpinnerView, context: Context) {
            view.geometry = ring
            view.color = color.resolve(in: context.environment).cgColor
            view.redraw()
            view.turns = turns
        }
    }
#endif

#Preview("Light") {
    HStack(spacing: Spacing.l) {
        ForEach(IconSize.allCases, id: \.self) { Spinner(size: $0) }
    }
    .previewSurface(.light)
}

#Preview("Dark") {
    HStack(spacing: Spacing.l) {
        ForEach(IconSize.allCases, id: \.self) { Spinner(size: $0) }
    }
    .previewSurface(.dark)
}
