#if os(macOS)
    import AppKit

    /// MarkdownMemoLayout keeps the layout of each block of a message being written, so a token
    /// lays out again the block it lands in alone.
    public final class MarkdownMemoLayout: @unchecked Sendable {
        /// CodeState is which blocks of code of a message are unfolded and which were just copied,
        /// by their order.
        struct CodeState: Equatable {
            var unfolded: Set<Int>
            var copied: Set<Int>

            /// The state of the blocks of code of the given orders alone.
            func restricted(to codes: Range<Int>) -> CodeState {
                CodeState(unfolded: unfolded.filter(codes.contains), copied: copied.filter(codes.contains))
            }
        }

        /// Key is what a block was laid out from: its source, the width, the reading size, the zoom,
        /// and the order of its first block of code in the message.
        struct Key: Equatable {
            let source: BlockSource
            let width: CGFloat
            let readingSize: ReadingSize
            var zoom = Zoom.current
            let firstCode: Int
        }

        private struct Kept {
            let key: Key
            let codeCount: Int
            /// The state of its own blocks of code.
            let codes: CodeState
            let layout: RowLayout
        }

        private var kept: [Kept?] = []

        public init() {}

        /// The layout kept of the block at index, if it was laid out from the same key and its
        /// blocks of code are folded and copied as they were.
        func layout(at index: Int, key: Key, codes: CodeState) -> (layout: RowLayout, codeCount: Int)? {
            guard kept.indices.contains(index), let entry = kept[index], entry.key == key,
                codes.restricted(to: key.firstCode..<(key.firstCode + entry.codeCount)) == entry.codes
            else { return nil }
            return (entry.layout, entry.codeCount)
        }

        /// Keeps the layout of the block at index.
        func keep(_ layout: RowLayout, at index: Int, key: Key, codeCount: Int, codes: CodeState) {
            while kept.count <= index { kept.append(nil) }
            kept[index] = Kept(
                key: key, codeCount: codeCount,
                codes: codes.restricted(to: key.firstCode..<(key.firstCode + codeCount)), layout: layout)
        }

        /// Forgets the blocks past count, which the message no longer holds.
        func trim(to count: Int) {
            if kept.count > count { kept.removeLast(kept.count - count) }
        }
    }

    /// FoldFooterLayout lays out the grey line under a cut content: a chevron and "Afficher les N
    /// lignes", or "Réduire".
    public struct FoldFooterLayout: Sendable {
        public let title: String
        public let isExpanded: Bool

        public init(title: String, isExpanded: Bool) {
            self.title = title
            self.isExpanded = isExpanded
        }

        /// What it draws from a point, and the frame a click on it takes.
        public func layout(at origin: CGPoint) -> (items: [DrawItem], frame: CGRect) {
            let text = TextBlock(
                NativeText.label(title, style: .subtitle, color: .textSecondary), width: .greatestFiniteMagnitude,
                selectable: false)
            let top = origin.y + Spacing.xxs
            let icon = CGRect(x: origin.x, y: top, width: IconSize.small.points, height: text.size.height)
            let textOrigin = CGPoint(x: icon.maxX + Spacing.xxs, y: top)
            let frame = CGRect(
                x: origin.x, y: origin.y, width: textOrigin.x + text.size.width - origin.x,
                height: Spacing.xxs + text.size.height)
            let chevron = DrawItem.symbol(
                isExpanded ? .chevronUp : .chevronDown, frame: icon, size: .small, color: .textSecondary, rotation: 0)
            return ([chevron, .text(text, origin: textOrigin, clip: nil)], frame)
        }
    }
#endif
