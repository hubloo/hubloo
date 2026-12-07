#if os(macOS)
    import AppKit

    /// DiagramInk is how a diagram draws, shared by the flowchart and the sequence diagram: its
    /// labels, its outlines, its lines and their heads. A compact ink writes the labels in the
    /// smaller style, for a diagram too wide at the reading size.
    struct DiagramInk {
        let isCompact: Bool

        /// The grey of the outlines, the lines and their heads, as the icons of the tools.
        static let stroke: NativeColor = .textSecondary
        /// The grey of the lifelines of a sequence diagram, quieter than its messages.
        static let quiet: NativeColor = .strongFill
        /// The grey of the card, under a label that cuts a line.
        static let mask: NativeColor = .surfaceSecondary
        /// The length of an arrowhead, from its base to its tip.
        static var headLength: CGFloat { Spacing.s }

        /// The style of the labels of the nodes and the participants.
        var labelStyle: TextStyle { isCompact ? .subtitle : .text }

        /// The padding between a label and its outline.
        var padding: CGSize {
            isCompact ? CGSize(width: Spacing.s, height: Spacing.xxs) : CGSize(width: Spacing.sm, height: Spacing.xs)
        }

        /// The label of a node or a participant: in bold when highlighted, its lines centered, no
        /// wider than maxWidth.
        func label(_ string: String, isHighlighted: Bool, maxWidth: CGFloat) -> TextBlock {
            let text = NativeText.label(string, style: labelStyle, weight: isHighlighted ? .semibold : nil)
            return Self.centered(text, maxWidth: maxWidth)
        }

        /// The grey label of a line, in the smaller style, its lines centered, no wider than
        /// maxWidth.
        func lineLabel(_ string: String, maxWidth: CGFloat, color: NativeColor = .textSecondary) -> TextBlock {
            Self.centered(NativeText.label(string, style: .subtitle, color: color), maxWidth: maxWidth)
        }

        /// text laid out as wide as its longest line within maxWidth, every line centered on it.
        private static func centered(_ text: NSAttributedString, maxWidth: CGFloat) -> TextBlock {
            let measured = TextBlock(text, width: max(maxWidth, 1))
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let centered = NSMutableAttributedString(attributedString: text)
            centered.addAttribute(
                .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: centered.length))
            return TextBlock(centered, width: max(measured.usedWidth, 1))
        }

        /// The outline of a node or a participant along path: grey, twice as heavy for what the
        /// agent highlights, whose label is in bold. No color: an accent outline would read as the
        /// focus ring of a control.
        static func outline(_ path: CGPath, isHighlighted: Bool) -> DrawItem {
            .stroke(RowPath(path), color: stroke, width: isHighlighted ? Spacing.xxxs : Spacing.hairline, dash: [])
        }

        /// A label over a line: the grey of the card under it, so the line stops at its edges.
        static func masked(_ block: TextBlock, center: CGPoint) -> [DrawItem] {
            let origin = CGPoint(x: center.x - block.size.width / 2, y: center.y - block.size.height / 2)
            let frame = CGRect(origin: origin, size: block.size).insetBy(dx: -Spacing.xxs, dy: -Spacing.xxxs)
            return [.fill(frame, radius: Spacing.xxs, color: mask), .text(block, origin: origin, clip: nil)]
        }

        /// A path stroked in the grey of the lines, solid, dotted or thick.
        static func line(_ path: CGPath, _ line: DiagramLine, color: NativeColor = stroke) -> DrawItem {
            switch line {
            case .solid: .stroke(RowPath(path), color: color, width: Spacing.hairline, dash: [])
            case .dotted:
                .stroke(RowPath(path), color: color, width: Spacing.hairline, dash: [Spacing.inset, Spacing.inset])
            case .thick: .stroke(RowPath(path), color: color, width: Spacing.xxxs, dash: [])
            }
        }

        /// The head of a line ending at tip, running along direction, a unit vector: a filled
        /// arrowhead, or a cross a little before the tip.
        static func head(_ kind: Head, tip: CGPoint, direction: CGVector, color: NativeColor = stroke) -> DrawItem {
            let width = Spacing.xxxs
            let path = CGMutablePath()
            let normal = CGVector(dx: -direction.dy, dy: direction.dx)
            switch kind {
            case .arrow:
                // A triangle stroked as wide as it is thin inside reads as filled, its corners round.
                let inset = width / 2
                let point = tip.moved(direction, by: -inset)
                let base = tip.moved(direction, by: -(headLength - inset))
                let half = headLength / 2 - inset
                let left = base.moved(normal, by: half)
                let right = base.moved(normal, by: -half)
                path.addLines(between: [point, left, right, point])
                path.closeSubpath()
                path.addLines(between: [base, point])
            case .cross:
                let center = tip.moved(direction, by: -headLength / 2)
                let half = headLength / 2.5
                let one = CGVector(dx: direction.dx + normal.dx, dy: direction.dy + normal.dy)
                let other = CGVector(dx: direction.dx - normal.dx, dy: direction.dy - normal.dy)
                path.addLines(between: [center.moved(one, by: -half), center.moved(one, by: half)])
                path.addLines(between: [center.moved(other, by: -half), center.moved(other, by: half)])
            }
            return .stroke(RowPath(path), color: color, width: width, dash: [])
        }

        /// The heads a line takes at its start and at its end.
        static func heads(_ arrow: DiagramArrow) -> (start: Head?, end: Head?) {
            switch arrow {
            case .end: (nil, .arrow)
            case .none: (nil, nil)
            case .both: (.arrow, .arrow)
            case .cross: (nil, .cross)
            }
        }

        /// Head is the head of a line.
        enum Head {
            case arrow
            case cross

            /// How far the line stops before the tip: at the base of an arrowhead, in the middle of
            /// a cross.
            var room: CGFloat {
                switch self {
                case .arrow: DiagramInk.headLength - Spacing.hairline
                case .cross: DiagramInk.headLength / 2
                }
            }
        }
    }

    /// DiagramSide is a side of a node, where its lines leave or reach it.
    enum DiagramSide {
        case top
        case bottom
        case left
        case right

        /// The unit vector pointing out of the node on the side.
        var outward: CGVector {
            switch self {
            case .top: CGVector(dx: 0, dy: -1)
            case .bottom: CGVector(dx: 0, dy: 1)
            case .left: CGVector(dx: -1, dy: 0)
            case .right: CGVector(dx: 1, dy: 0)
            }
        }

        var isHorizontal: Bool { self == .top || self == .bottom }
    }

    extension DiagramShape {
        /// The size of a node of the shape around a label of size label, padded by padding.
        func size(around label: CGSize, padding: CGSize) -> CGSize {
            let box = CGSize(width: label.width + padding.width * 2, height: label.height + padding.height * 2)
            switch self {
            case .rectangle, .rounded:
                return box
            case .stadium:
                return CGSize(width: label.width + box.height, height: box.height)
            case .circle:
                let side = max((label.width * label.width + label.height * label.height).squareRoot(), label.height)
                return CGSize(width: side + padding.height * 2, height: side + padding.height * 2)
            case .diamond:
                // The smallest rhombus around a rectangle is twice as wide and twice as high.
                return CGSize(
                    width: (label.width + padding.height * 2) * 2, height: (label.height + padding.height) * 2)
            case .hexagon:
                return CGSize(width: box.width + Self.hexagonPoint(box.height) * 2, height: box.height)
            case .cylinder:
                return CGSize(width: box.width, height: box.height + Self.cap * 3)
            }
        }

        /// The center of the label in a node of the shape in frame: under the cap of a cylinder.
        func labelCenter(in frame: CGRect) -> CGPoint {
            CGPoint(x: frame.midX, y: self == .cylinder ? frame.midY + Self.cap / 2 : frame.midY)
        }

        /// The outline of a node of the shape in frame.
        func outline(in frame: CGRect) -> CGPath {
            switch self {
            case .rectangle, .rounded, .stadium:
                let radius = min(cornerRadius(frame), frame.width / 2, frame.height / 2)
                return CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)
            case .circle:
                return CGPath(ellipseIn: frame, transform: nil)
            case .diamond:
                let path = CGMutablePath()
                path.addLines(between: [
                    CGPoint(x: frame.midX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.midY),
                    CGPoint(x: frame.midX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.midY),
                ])
                path.closeSubpath()
                return path
            case .hexagon:
                let point = Self.hexagonPoint(frame.height)
                let path = CGMutablePath()
                path.addLines(between: [
                    CGPoint(x: frame.minX + point, y: frame.minY), CGPoint(x: frame.maxX - point, y: frame.minY),
                    CGPoint(x: frame.maxX, y: frame.midY), CGPoint(x: frame.maxX - point, y: frame.maxY),
                    CGPoint(x: frame.minX + point, y: frame.maxY), CGPoint(x: frame.minX, y: frame.midY),
                ])
                path.closeSubpath()
                return path
            case .cylinder:
                return Self.cylinder(in: frame)
            }
        }

        /// How far from the middle of a side a line may leave or reach it, along the side: the half
        /// of its straight part, less a margin; zero for a side that is a point or a curve.
        func reach(on side: DiagramSide, in frame: CGRect) -> CGFloat {
            let half = side.isHorizontal ? frame.width / 2 : frame.height / 2
            let straight: CGFloat =
                switch (self, side.isHorizontal) {
                case (.rectangle, _), (.rounded, _): half - cornerRadius(frame)
                case (.stadium, true): half - frame.height / 2
                case (.hexagon, true): half - Self.hexagonPoint(frame.height)
                case (.cylinder, false): half - Self.cap * 2
                default: 0
                }
            return max(straight - Spacing.xs, 0)
        }

        /// The point of side at offset from its middle, along it.
        func port(on side: DiagramSide, offset: CGFloat, in frame: CGRect) -> CGPoint {
            switch side {
            case .top: CGPoint(x: frame.midX + offset, y: frame.minY)
            case .bottom: CGPoint(x: frame.midX + offset, y: frame.maxY)
            case .left: CGPoint(x: frame.minX, y: frame.midY + offset)
            case .right: CGPoint(x: frame.maxX, y: frame.midY + offset)
            }
        }

        /// The radius of the corners of a rectangle of the shape.
        private func cornerRadius(_ frame: CGRect) -> CGFloat {
            switch self {
            case .rectangle: Spacing.xxxs
            case .rounded: Radius.small
            default: frame.height / 2
            }
        }

        /// The half-height of the ellipses of a cylinder.
        private static var cap: CGFloat { Spacing.xxs }

        /// How far the points of a hexagon height high stand out of its sides.
        private static func hexagonPoint(_ height: CGFloat) -> CGFloat {
            (height * 0.3).rounded()
        }

        /// A cylinder in frame: its top a whole ellipse, its bottom half of one.
        private static func cylinder(in frame: CGRect) -> CGPath {
            let path = CGMutablePath()
            path.addEllipse(in: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: cap * 2))
            let bottom = frame.maxY - cap
            // The bottom half of the ellipse, as two quarters of Bézier curves.
            let bend = 0.5523
            path.move(to: CGPoint(x: frame.minX, y: frame.minY + cap))
            path.addLine(to: CGPoint(x: frame.minX, y: bottom))
            path.addCurve(
                to: CGPoint(x: frame.midX, y: frame.maxY),
                control1: CGPoint(x: frame.minX, y: bottom + cap * bend),
                control2: CGPoint(x: frame.midX - frame.width / 2 * bend, y: frame.maxY))
            path.addCurve(
                to: CGPoint(x: frame.maxX, y: bottom),
                control1: CGPoint(x: frame.midX + frame.width / 2 * bend, y: frame.maxY),
                control2: CGPoint(x: frame.maxX, y: bottom + cap * bend))
            path.addLine(to: CGPoint(x: frame.maxX, y: frame.minY + cap))
            return path
        }
    }

    extension CGPoint {
        /// The point moved along vector by distance.
        func moved(_ vector: CGVector, by distance: CGFloat) -> CGPoint {
            CGPoint(x: x + vector.dx * distance, y: y + vector.dy * distance)
        }
    }
#endif
