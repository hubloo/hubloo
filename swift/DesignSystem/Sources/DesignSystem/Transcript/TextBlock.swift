#if os(macOS)
    import AppKit

    /// TextBlock is a text laid out by TextKit at a width, once, ready to draw as many times as its
    /// row comes back into view. It is built on any thread and then only read: the bands of its row
    /// draw it away from the main thread while the main thread asks where a point falls in it, one
    /// at a time, under its lock.
    public final class TextBlock: @unchecked Sendable {
        /// The text, with its fonts, colors and links.
        public let text: NSAttributedString
        /// The size of the text laid out, from its origin to the end of its widest line.
        public let size: CGSize
        /// The width of its widest line alone, whatever its alignment: its natural width.
        public let usedWidth: CGFloat
        /// Whether the reader selects and copies the text: a message, code, a cell, not a label of
        /// the row such as "Copy" or the marker of a list.
        public let isSelectable: Bool
        private let storage: NSTextStorage
        private let layoutManager: NSLayoutManager
        private let container: NSTextContainer
        /// Keeps one thread at a time in the layout manager.
        private let lock = NSLock()

        /// The text laid out within width; maximumLines cuts it with the given break mode, which
        /// truncates the last line it keeps.
        public init(
            _ text: NSAttributedString, width: CGFloat, maximumLines: Int = 0,
            lineBreak: NSLineBreakMode = .byWordWrapping, selectable: Bool = true
        ) {
            self.text = text
            isSelectable = selectable
            storage = NSTextStorage(attributedString: text)
            layoutManager = NSLayoutManager()
            // Glyphs laid out ahead of time would be laid out again when drawn: none is deferred.
            layoutManager.allowsNonContiguousLayout = false
            layoutManager.usesFontLeading = true
            container = NSTextContainer(size: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            container.maximumNumberOfLines = maximumLines
            container.lineBreakMode = lineBreak
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container)
            size = CGSize(width: ceil(used.maxX), height: ceil(used.maxY))
            usedWidth = ceil(used.width)
        }

        /// The length of the text, in UTF-16 units.
        public var length: Int { text.length }

        /// Draws the text with its top left corner at origin, in a flipped context; only the lines
        /// crossing rect, given from that corner, when given.
        public func draw(at origin: CGPoint, in rect: CGRect? = nil) {
            lock.lock()
            defer { lock.unlock() }
            let glyphs =
                if let rect { layoutManager.glyphRange(forBoundingRect: rect, in: container) } else {
                    layoutManager.glyphRange(for: container)
                }
            guard glyphs.length > 0 else { return }
            layoutManager.drawBackground(forGlyphRange: glyphs, at: origin)
            layoutManager.drawGlyphs(forGlyphRange: glyphs, at: origin)
        }

        /// The rectangles a range of characters covers, from the top left corner of the text.
        public func rects(for range: NSRange) -> [CGRect] {
            lock.lock()
            defer { lock.unlock() }
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rects: [CGRect] = []
            layoutManager.enumerateEnclosingRects(
                forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: container
            ) { rect, _ in rects.append(rect) }
            return rects
        }

        /// The character under a point given from the top left corner of the text, or the nearest
        /// one: the start of the text above it, its end below it.
        public func characterIndex(at point: CGPoint) -> Int {
            if point.y < 0 { return 0 }
            if point.y > size.height { return length }
            lock.lock()
            defer { lock.unlock() }
            var fraction: CGFloat = 0
            let index = layoutManager.characterIndex(
                for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
            return min(index + (fraction > 0.5 ? 1 : 0), length)
        }

        /// The link under a point given from the top left corner of the text, if any and if a link of
        /// the agent may open it (`SafeLink`): whatever drew the text, a click opens nothing else.
        public func link(at point: CGPoint) -> URL? {
            guard point.x >= 0, point.y >= 0, point.x <= size.width, point.y <= size.height else { return nil }
            lock.lock()
            defer { lock.unlock() }
            var fraction: CGFloat = 0
            let index = layoutManager.characterIndex(
                for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
            guard index < length else { return nil }
            // A point past the end of a line lands on its last character: it is no hit.
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            let bounds = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            guard bounds.insetBy(dx: -1, dy: -1).contains(point) else { return nil }
            return Self.safeLink(text.attribute(.link, at: index, effectiveRange: nil))
        }

        /// The address a link attribute holds, as a URL or as a string, nil when it holds none or one
        /// no link of the agent may open: the one check the click, the pointer and VoiceOver share.
        static func safeLink(_ value: Any?) -> URL? {
            let url: URL? =
                switch value {
                case let url as URL: url
                case let string as String: URL(string: string)
                default: nil
                }
            return url.flatMap { SafeLink.allows($0) ? $0 : nil }
        }

        /// The baseline of the first line, from the top of the text: what a marker beside the text
        /// lines up with.
        public var firstBaseline: CGFloat {
            guard length > 0 else { return 0 }
            lock.lock()
            defer { lock.unlock() }
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            return fragment.minY + layoutManager.location(forGlyphAt: 0).y
        }
    }
#endif
