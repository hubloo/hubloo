#if os(macOS)
    import AppKit

    /// AnnotationGeometry places the marks of an image drawn in a frame, from the pixels of the image
    /// to the points of the frame and back, for the drawn card and its editor alike: a mark is drawn
    /// the same wherever it shows.
    struct AnnotationGeometry {
        let pixelSize: CGSize
        let frame: CGRect

        /// The width of the line of a mark.
        static var lineWidth: CGFloat { Spacing.xxxs }
        /// The side of the disc a mark is numbered in.
        static var badgeSide: CGFloat { Zoom.current.points(16) }
        /// The length of each side of the head of an arrow.
        static var headLength: CGFloat { Zoom.current.points(10) }
        /// The angle between the shaft of an arrow and each side of its head.
        static let headAngle: CGFloat = .pi / 6
        /// The room around the words of a text mark.
        static var textPadding: CGSize { CGSize(width: Spacing.xxs, height: Spacing.xxxs) }
        /// The least room the words of a text mark take before they move left.
        static var textLeastWidth: CGFloat { Zoom.current.points(120) }
        /// The most lines the words of a text mark take.
        static let textLines = 3

        /// The points of the frame a pixel of the image takes.
        var scale: CGFloat {
            pixelSize.width > 0 ? frame.width / pixelSize.width : 1
        }

        /// The point of the frame a pixel of the image stands at.
        func point(_ pixel: CGPoint) -> CGPoint {
            CGPoint(x: frame.minX + pixel.x * scale, y: frame.minY + pixel.y * scale)
        }

        /// The pixel of the image a point of the frame stands on, whole, within the image.
        func pixel(_ point: CGPoint) -> CGPoint {
            let width = pixelSize.width > 0 ? pixelSize.width : frame.width
            let height = pixelSize.height > 0 ? pixelSize.height : frame.height
            let left = ((point.x - frame.minX) / scale).rounded()
            let top = ((point.y - frame.minY) / scale).rounded()
            return CGPoint(x: min(max(left, 0), width), y: min(max(top, 0), height))
        }

        /// The line a mark strokes: the rectangle of a box, the shaft and the head of an arrow, the
        /// line of a pen; nil for words, or a mark of too few points.
        func path(_ mark: AnnotationMark) -> CGPath? {
            let points = mark.points.map(point)
            let path = CGMutablePath()
            switch mark.shape {
            case .box:
                guard points.count >= 2 else { return nil }
                path.addRect(
                    CGRect(
                        x: min(points[0].x, points[1].x), y: min(points[0].y, points[1].y),
                        width: abs(points[1].x - points[0].x), height: abs(points[1].y - points[0].y)))
            case .arrow:
                guard points.count >= 2 else { return nil }
                let tail = points[0]
                let head = points[1]
                path.move(to: tail)
                path.addLine(to: head)
                let angle = atan2(tail.y - head.y, tail.x - head.x)
                let length = Self.headLength
                path.move(
                    to: CGPoint(
                        x: head.x + length * cos(angle + Self.headAngle),
                        y: head.y + length * sin(angle + Self.headAngle)))
                path.addLine(to: head)
                path.addLine(
                    to: CGPoint(
                        x: head.x + length * cos(angle - Self.headAngle),
                        y: head.y + length * sin(angle - Self.headAngle)))
            case .pen:
                guard points.count >= 2 else { return nil }
                path.addLines(between: points)
            case .text:
                return nil
            }
            return path
        }

        /// The center of the disc the number of a mark sits in: on the top left corner of a box,
        /// the tail of an arrow, the start of a line, kept whole within the frame; nil for words.
        func badgeCenter(_ mark: AnnotationMark) -> CGPoint? {
            guard mark.shape != .text, !mark.points.isEmpty else { return nil }
            var anchor = point(mark.points[0])
            if mark.shape == .box, mark.points.count >= 2 {
                let corner = point(mark.points[1])
                anchor = CGPoint(x: min(anchor.x, corner.x), y: min(anchor.y, corner.y))
            }
            let half = Self.badgeSide / 2
            return CGPoint(
                x: min(max(anchor.x, frame.minX + half), max(frame.maxX - half, frame.minX + half)),
                y: min(max(anchor.y, frame.minY + half), max(frame.maxY - half, frame.minY + half)))
        }

        /// Where the label of the words of a text mark starts, and the widest its words are laid out:
        /// from its point to the right edge of the frame, moved left when that leaves less than
        /// `textLeastWidth`; nil for any other mark.
        func textPlacement(_ mark: AnnotationMark) -> (origin: CGPoint, wordsWidth: CGFloat)? {
            guard mark.shape == .text, let first = mark.points.first else { return nil }
            let start = point(first)
            let room = max(frame.maxX - start.x, min(frame.width, Self.textLeastWidth))
            let origin = CGPoint(x: max(min(start.x, frame.maxX - room), frame.minX), y: start.y)
            return (origin, max(room - Self.textPadding.width * 2, 1))
        }

        /// The label of the words of a text mark laid out at size, with its padding: where
        /// `textPlacement` starts it, moved up as far as the bottom of the frame needs.
        func textFrame(_ mark: AnnotationMark, size: CGSize) -> CGRect? {
            guard let placement = textPlacement(mark) else { return nil }
            let padding = Self.textPadding
            let box = CGSize(width: size.width + padding.width * 2, height: size.height + padding.height * 2)
            let top = max(min(placement.origin.y, frame.maxY - box.height), frame.minY)
            return CGRect(x: placement.origin.x, y: top, width: box.width, height: box.height)
        }

        /// What the marks draw in the frame, in their order: the line of each, its number on it, and
        /// the words of a text on their red label.
        func items(_ marks: [AnnotationMark]) -> [DrawItem] {
            var lines: [DrawItem] = []
            var labels: [DrawItem] = []
            for (index, mark) in marks.enumerated() {
                if let path = path(mark) {
                    lines.append(.stroke(RowPath(path), color: .danger, width: Self.lineWidth, dash: []))
                }
                if let center = badgeCenter(mark) {
                    labels += Self.badge(index + 1, center: center)
                }
                if let placement = textPlacement(mark), let note = mark.trimmedNote {
                    let block = TextBlock(
                        NativeText.label(note, style: .text, color: .onAccent), width: placement.wordsWidth,
                        maximumLines: Self.textLines, lineBreak: .byTruncatingTail, selectable: false)
                    guard let box = textFrame(mark, size: block.size) else { continue }
                    labels.append(.fill(box, radius: Radius.tight, color: .dangerFill))
                    let padding = Self.textPadding
                    labels.append(
                        .text(
                            block, origin: CGPoint(x: box.minX + padding.width, y: box.minY + padding.height),
                            clip: nil))
                }
            }
            // The numbers and the words stand over every line.
            return lines + labels
        }

        /// The number of a mark in its red disc, centered on center.
        static func badge(_ number: Int, center: CGPoint) -> [DrawItem] {
            let side = badgeSide
            let disc = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
            let label = TextBlock(
                NativeText.label(
                    number.formatted(.number.grouping(.never)), style: .subtitle, color: .onAccent, weight: .semibold),
                width: side * 2, maximumLines: 1, selectable: false)
            return [
                .fill(disc, radius: side / 2, color: .dangerFill),
                .text(
                    label,
                    origin: CGPoint(x: center.x - label.size.width / 2, y: center.y - label.size.height / 2),
                    clip: nil),
            ]
        }
    }
#endif
