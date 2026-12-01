import CoreGraphics
import Foundation

/// SelectionPoint is a place in a document of several texts: the path of the text, which orders
/// the texts as they read, and an offset in it, in UTF-16 units.
public struct SelectionPoint: Comparable, Hashable, Sendable {
    public let path: [Int]
    public let offset: Int

    public init(path: [Int], offset: Int) {
        self.path = path
        self.offset = offset
    }

    public static func < (lhs: SelectionPoint, rhs: SelectionPoint) -> Bool {
        lhs.path == rhs.path ? lhs.offset < rhs.offset : SelectionPath.precedes(lhs.path, rhs.path)
    }
}

/// SelectionPath orders the paths of the texts of a document: by their first index, then their
/// next, a path coming before the longer paths it starts.
enum SelectionPath {
    static func precedes(_ lhs: [Int], _ rhs: [Int]) -> Bool {
        lhs.lexicographicallyPrecedes(rhs)
    }

    /// Whether path lies under prefix.
    static func path(_ path: [Int], startsWith prefix: [Int]) -> Bool {
        path.count >= prefix.count && path.starts(with: prefix)
    }
}

/// SelectionJoiner says what stands between a text and the one before it when a selection holding
/// both is copied: a blank line between blocks, a line between the items of a list or the rows of
/// a table, a tab between the cells of a row.
public enum SelectionJoiner: Sendable, Hashable {
    case block
    case line
    case cell

    var separator: String {
        switch self {
        case .block: "\n\n"
        case .line: "\n"
        case .cell: "\t"
        }
    }
}

/// SelectionFragment is one text of a document: where it reads, how it joins the one before, and
/// its characters.
struct SelectionFragment: Equatable {
    let path: [Int]
    let joiner: SelectionJoiner
    let text: String
}

/// TextSelection is a selection running from where the reader pressed, its anchor, to where they
/// are, its focus, over as many texts as lie between them.
public struct TextSelection: Equatable, Sendable {
    public var anchor: SelectionPoint
    public var focus: SelectionPoint

    public init(anchor: SelectionPoint, focus: SelectionPoint) {
        self.anchor = anchor
        self.focus = focus
    }

    /// The selection of nothing, at the given point.
    public init(at point: SelectionPoint) {
        self.init(anchor: point, focus: point)
    }

    var lower: SelectionPoint { min(anchor, focus) }
    var upper: SelectionPoint { max(anchor, focus) }

    /// Whether the selection holds no character.
    public var isEmpty: Bool { anchor == focus }

    /// The characters selected of the text at path, length long, in UTF-16 units; nil when the
    /// selection holds none of them.
    func range(in path: [Int], length: Int) -> NSRange? {
        let lower = lower
        let upper = upper
        guard !isEmpty else { return nil }
        if path != lower.path, SelectionPath.precedes(path, lower.path) { return nil }
        if path != upper.path, SelectionPath.precedes(upper.path, path) { return nil }
        let start = path == lower.path ? min(max(lower.offset, 0), length) : 0
        let end = path == upper.path ? min(max(upper.offset, 0), length) : length
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    /// The text the selection copies from the given fragments: the characters it holds of each, in
    /// the order they read, joined as their joiners say.
    func copiedText(of fragments: [SelectionFragment]) -> String {
        var copied = ""
        for fragment in fragments.sorted(by: { SelectionPath.precedes($0.path, $1.path) }) {
            let text = fragment.text as NSString
            guard let range = range(in: fragment.path, length: text.length) else { continue }
            if !copied.isEmpty { copied += fragment.joiner.separator }
            copied += text.substring(with: range)
        }
        return copied
    }
}

/// SelectionHit finds which text a point of a drag falls on, as a browser does: the text under
/// it, else the closest one on its line, else the start of the first text below it, or the end of
/// the last text when none is below.
enum SelectionHit: Equatable {
    /// The point falls on the line of the text at path: the text finds the character.
    case inside([Int])
    /// The point lies before the text at path.
    case start([Int])
    /// The point lies after the text at path.
    case end([Int])

    /// The hit of point among texts laid out at frames, in coordinates growing downwards.
    static func pick(_ point: CGPoint, in frames: [(path: [Int], frame: CGRect)]) -> SelectionHit? {
        let ordered = frames.sorted { SelectionPath.precedes($0.path, $1.path) }
        guard let last = ordered.last else { return nil }
        let onLine = ordered.filter { $0.frame.minY <= point.y && point.y <= $0.frame.maxY }
        if let closest = onLine.min(by: { distance(point.x, $0.frame) < distance(point.x, $1.frame) }) {
            return .inside(closest.path)
        }
        if let below = ordered.filter({ $0.frame.minY > point.y }).min(by: { $0.frame.minY < $1.frame.minY }) {
            return .start(below.path)
        }
        return .end(last.path)
    }

    private static func distance(_ abscissa: CGFloat, _ frame: CGRect) -> CGFloat {
        abscissa < frame.minX ? frame.minX - abscissa : max(abscissa - frame.maxX, 0)
    }
}
