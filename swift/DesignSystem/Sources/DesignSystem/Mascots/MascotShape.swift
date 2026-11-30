import SwiftUI

/// The layers of a mascot, painted one over the other.
public enum MascotPart: CaseIterable, Sendable {
    /// The silhouette, in the mascot color.
    case body
    /// The eyes, the mouth, the visor: in the background color, as if cut through the body.
    case face
    /// What is drawn over the face in the mascot color: the eyes of the robot behind its visor.
    case details
    /// The cheeks, in the background color, faded.
    case blush
}

/// One layer of a mascot, drawn on a square of 32 units scaled to the frame it is given.
public struct MascotShape: Shape {
    /// The drawing.
    public let mascot: Mascot
    /// The layer of the drawing.
    public let part: MascotPart

    /// The given layer of the given mascot.
    public init(_ mascot: Mascot, part: MascotPart) {
        self.mascot = mascot
        self.part = part
    }

    public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 32
        let transform = CGAffineTransform(
            translationX: rect.midX - side / 2, y: rect.midY - side / 2
        ).scaledBy(x: scale, y: scale)
        return MascotPaths.path(of: mascot, part: part).applying(transform)
    }
}

/// The drawings of the mascots, on a square of 32 units.
enum MascotPaths {
    static func path(of mascot: Mascot, part: MascotPart) -> Path {
        switch mascot {
        case .drop: drop(part)
        case .robot: robot(part)
        case .ghost: ghost(part)
        case .kitten: kitten(part)
        }
    }

    private static func drop(_ part: MascotPart) -> Path {
        var path = Path()
        switch part {
        case .body:
            path.move(to: CGPoint(x: 16, y: 3))
            path.addCurve(
                to: CGPoint(x: 25, y: 19), control1: CGPoint(x: 21, y: 9.5), control2: CGPoint(x: 25, y: 14.2))
            path.addArc(
                center: CGPoint(x: 16, y: 19), radius: 9, startAngle: .degrees(0), endAngle: .degrees(180),
                clockwise: false)
            path.addCurve(to: CGPoint(x: 16, y: 3), control1: CGPoint(x: 7, y: 14.2), control2: CGPoint(x: 11, y: 9.5))
            path.closeSubpath()
        case .face:
            path.addPath(circle(12.6, 19, 1.7))
            path.addPath(circle(19.4, 19, 1.7))
            path.addPath(smile(from: CGPoint(x: 13.5, y: 23.2), width: 5, depth: 1.2, lineWidth: 1.4))
        case .details, .blush:
            break
        }
        return path
    }

    private static func robot(_ part: MascotPart) -> Path {
        var path = Path()
        switch part {
        case .body:
            var antenna = Path()
            antenna.move(to: CGPoint(x: 16, y: 4))
            antenna.addLine(to: CGPoint(x: 16, y: 8))
            // A union rather than two subpaths: the outline of a stroke winds the other way and
            // would cut a hole where it overlaps the ball.
            path.addPath(antenna.strokedPath(StrokeStyle(lineWidth: 2, lineCap: .round)).union(circle(16, 3.5, 2)))
            path.addRoundedRect(in: CGRect(x: 6, y: 8, width: 20, height: 17), cornerSize: CGSize(width: 6, height: 6))
            path.addRoundedRect(
                in: CGRect(x: 3.5, y: 14, width: 3, height: 5), cornerSize: CGSize(width: 1.5, height: 1.5))
            path.addRoundedRect(
                in: CGRect(x: 25.5, y: 14, width: 3, height: 5), cornerSize: CGSize(width: 1.5, height: 1.5))
        case .face:
            path.addRoundedRect(
                in: CGRect(x: 9.5, y: 12.5, width: 13, height: 7), cornerSize: CGSize(width: 3.5, height: 3.5))
        case .details:
            path.addPath(circle(13.3, 16, 1.5))
            path.addPath(circle(18.7, 16, 1.5))
        case .blush:
            break
        }
        return path
    }

    private static func ghost(_ part: MascotPart) -> Path {
        var path = Path()
        switch part {
        case .body:
            path.move(to: CGPoint(x: 7, y: 15))
            path.addArc(
                center: CGPoint(x: 16, y: 15), radius: 9, startAngle: .degrees(180), endAngle: .degrees(360),
                clockwise: false)
            let hem: [(CGFloat, CGFloat)] = [(25, 27), (22, 24.8), (19, 27), (16, 24.8), (13, 27), (10, 24.8), (7, 27)]
            for (pointX, pointY) in hem {
                path.addLine(to: CGPoint(x: pointX, y: pointY))
            }
            path.closeSubpath()
        case .face:
            path.addEllipse(in: CGRect(x: 11.1, y: 13.3, width: 3.4, height: 4.4))
            path.addEllipse(in: CGRect(x: 17.5, y: 13.3, width: 3.4, height: 4.4))
        case .blush:
            path.addPath(circle(10.5, 20, 1.3))
            path.addPath(circle(21.5, 20, 1.3))
        case .details:
            break
        }
        return path
    }

    private static func kitten(_ part: MascotPart) -> Path {
        var path = Path()
        switch part {
        case .body:
            path.move(to: CGPoint(x: 6, y: 12))
            for (pointX, pointY) in [(7, 4), (13, 9), (19, 9), (25, 4), (26, 12)] as [(CGFloat, CGFloat)] {
                path.addLine(to: CGPoint(x: pointX, y: pointY))
            }
            path.addArc(
                center: CGPoint(x: 16, y: 12), radius: 10, startAngle: .degrees(0), endAngle: .degrees(180),
                clockwise: false)
            path.closeSubpath()
        case .face:
            path.addPath(circle(12.5, 15.5, 1.6))
            path.addPath(circle(19.5, 15.5, 1.6))
            path.addLines([CGPoint(x: 15, y: 19), CGPoint(x: 17, y: 19), CGPoint(x: 16, y: 20.2)])
            path.closeSubpath()
            path.addPath(smile(from: CGPoint(x: 14, y: 21.2), width: 4, depth: 0.9, lineWidth: 1.3))
        case .details, .blush:
            break
        }
        return path
    }

    private static func circle(_ centerX: CGFloat, _ centerY: CGFloat, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: centerX - radius, y: centerY - radius, width: radius * 2, height: radius * 2))
    }

    /// A smile drawn as a stroke and turned into a filled outline, so every layer is filled alike.
    private static func smile(from start: CGPoint, width: CGFloat, depth: CGFloat, lineWidth: CGFloat) -> Path {
        var stroke = Path()
        stroke.move(to: start)
        stroke.addCurve(
            to: CGPoint(x: start.x + width, y: start.y),
            control1: CGPoint(x: start.x + width * 0.32, y: start.y + depth),
            control2: CGPoint(x: start.x + width * 0.68, y: start.y + depth))
        return stroke.strokedPath(StrokeStyle(lineWidth: lineWidth, lineCap: .round))
    }
}
