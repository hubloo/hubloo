#if os(macOS)
    import AppKit
    import SwiftUI

    /// MarkdownLayout lays out a message of the agent as `AgentMessage` draws it, for AppKit:
    /// headings, paragraphs, lists and tasks, quotes, tables, rules and blocks of code, the long
    /// ones folded.
    public struct MarkdownLayout: Sendable {
        /// The reading size of the conversation.
        public var readingSize: ReadingSize
        /// The tone of the text: secondary in a quote.
        public var tone: NativeColor
        /// What prefixes the commands of the blocks of code of the message, so the screen knows
        /// which message they belong to.
        public var key: String
        /// The blocks of code unfolded, by their order in the message.
        public var unfolded: Set<Int>
        /// The blocks of code just copied, which say so.
        public var copied: Set<Int>

        public init(
            readingSize: ReadingSize, tone: NativeColor = .textPrimary, key: String, unfolded: Set<Int> = [],
            copied: Set<Int> = []
        ) {
            self.readingSize = readingSize
            self.tone = tone
            self.key = key
            self.unfolded = unfolded
            self.copied = copied
        }

        /// The command that folds or unfolds the block of code of the given order.
        public static func foldCommand(key: String, code: Int) -> String { "\(key)/code-fold/\(code)" }
        /// The command a copy of the block of code of the given order runs once copied.
        public static func copyCommand(key: String, code: Int) -> String { "\(key)/code-copy/\(code)" }

        /// The message laid out at width, reusing what memo kept of the blocks that did not change.
        public func layout(_ rendered: RenderedMarkdown, width: CGFloat, memo: MarkdownMemoLayout? = nil) -> RowLayout {
            var context = MarkdownContext(layout: self)
            let codes = MarkdownMemoLayout.CodeState(unfolded: unfolded, copied: copied)
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            for (index, block) in rendered.blocks.enumerated() {
                let source = rendered.sources.indices.contains(index) ? rendered.sources[index] : nil
                let firstCode = context.codeCount
                let laid: RowLayout
                let key = source.map {
                    MarkdownMemoLayout.Key(source: $0, width: width, readingSize: readingSize, firstCode: firstCode)
                }
                if let key, let kept = memo?.layout(at: index, key: key, codes: codes) {
                    laid = kept.layout
                    context.codeCount += kept.codeCount
                } else {
                    laid = context.block(block, width: width, depth: 0)
                    if let key {
                        memo?.keep(laid, at: index, key: key, codeCount: context.codeCount - firstCode, codes: codes)
                    }
                }
                if index > 0 { top += Spacing.s }
                result.append(laid.offset(down: top))
                top += laid.height
            }
            memo?.trim(to: rendered.blocks.count)
            result.height = top
            return result
        }

        /// The widths of columns fitting a width: their natural widths, the last one widened to
        /// fill what is left, or the widest narrowed, none under minimum, when they overflow.
        static func fitColumns(_ natural: [CGFloat], into width: CGFloat, minimum: CGFloat) -> [CGFloat] {
            var widths = natural
            let total = widths.reduce(0, +)
            if total <= width {
                widths[widths.count - 1] += width - total
                return widths
            }
            // Lower a ceiling over the columns until they fit: the widest give up width first.
            var excess = total - width
            while excess > 0.5 {
                let widest = widths.max() ?? 0
                let candidates = widths.indices.filter { widths[$0] >= widest - 0.5 && widths[$0] > minimum }
                guard !candidates.isEmpty else { break }
                let next = widths.filter { $0 < widest - 0.5 }.max() ?? minimum
                let room = min(widest - max(next, minimum), excess / CGFloat(candidates.count))
                guard room > 0 else { break }
                for index in candidates { widths[index] -= room }
                excess -= room * CGFloat(candidates.count)
            }
            return widths
        }
    }

    /// MarkdownContext walks the blocks of a message, counting its blocks of code.
    struct MarkdownContext {
        let layout: MarkdownLayout
        var codeCount = 0

        var readingSize: ReadingSize { layout.readingSize }

        /// The style of a text of the message in a role and a tone.
        func style(_ role: ReadingRole, tone: NativeColor) -> NativeText.Style {
            NativeText.Style(role: role, readingSize: readingSize, color: tone)
        }

        mutating func blocks(_ blocks: [MarkdownBlock], width: CGFloat, depth: Int, tone: NativeColor) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            for (index, block) in blocks.enumerated() {
                let laid = self.block(block, width: width, depth: depth, tone: tone)
                if index > 0 { top += Spacing.s }
                result.append(laid.offset(down: top))
                top += laid.height
            }
            result.height = top
            return result
        }

        mutating func block(_ block: MarkdownBlock, width: CGFloat, depth: Int, tone: NativeColor? = nil)
            -> RowLayout
        {
            let tone = tone ?? layout.tone
            switch block {
            case .paragraph(let text):
                return Self.text(text, style: style(.text, tone: tone), width: width)
            case .heading(let level, let text):
                let top = level <= 2 ? Spacing.xs : Spacing.xxxs
                var laid = Self.text(text, style: style(.heading(level), tone: tone), width: width).offset(down: top)
                laid.height += top
                return laid
            case .code(let snippet):
                let order = codeCount
                codeCount += 1
                return code(snippet, order: order, width: width)
            case .quote(let inner):
                let indent = Spacing.m
                var laid = blocks(inner, width: width - indent, depth: depth, tone: .textSecondary).offset(
                    right: indent)
                laid.width = width
                laid.items.insert(
                    .fill(
                        CGRect(x: 0, y: 0, width: Spacing.xxxs, height: laid.height), radius: Spacing.xxxs / 2,
                        color: .rule), at: 0)
                return laid
            case .list(let list):
                return self.list(list, width: width, depth: depth, tone: tone)
            case .table(let table):
                return self.table(table, width: width, tone: tone)
            case .rule:
                return RowLayout(
                    width: width, height: Spacing.hairline + Spacing.xxs * 2,
                    items: [
                        .fill(
                            CGRect(x: 0, y: Spacing.xxs, width: width, height: Spacing.hairline), radius: 0,
                            color: .rule)
                    ])
            }
        }

        static func text(_ text: AttributedString, style: NativeText.Style, width: CGFloat) -> RowLayout {
            let block = TextBlock(NativeText.reading(text, style: style), width: width)
            return RowLayout(
                width: width, height: block.size.height, items: [.text(block, origin: .zero, clip: nil)])
        }

        private mutating func list(_ list: MarkdownList, width: CGFloat, depth: Int, tone: NativeColor) -> RowLayout {
            let markerWidth = Spacing.l
            let contentX = markerWidth + Spacing.xs
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            for (index, item) in list.items.enumerated() {
                if index > 0 { top += Spacing.xxs }
                let content = blocks(item.blocks, width: max(width - contentX, 1), depth: depth + 1, tone: tone)
                let baseline =
                    content.texts.first.map { $0.origin.y + $0.block.firstBaseline }
                    ?? NativeFont.reading(.text, at: readingSize).ascender
                result.append(content.offset(right: contentX, down: top))
                result.items.append(
                    contentsOf: marker(of: index, in: list, depth: depth, width: markerWidth, baseline: top + baseline))
                top += max(content.height, Self.lineHeight(readingSize))
            }
            result.height = top
            return result
        }

        /// The marker of an item of a list, ending at width, on the baseline of its first line: its
        /// number, its bullet by depth, or the box of a task.
        private func marker(of index: Int, in list: MarkdownList, depth: Int, width: CGFloat, baseline: CGFloat)
            -> [DrawItem]
        {
            if let isChecked = list.items[index].isChecked {
                let font = NativeFont.reading(.text, at: readingSize)
                let side = font.pointSize + Spacing.xxs
                let rect = CGRect(
                    x: width - side, y: baseline - font.ascender, width: side,
                    height: font.ascender - font.descender)
                return [
                    .symbol(
                        isChecked ? .taskDone : .taskPending, frame: rect, size: .medium,
                        color: isChecked ? .accentText : .textSecondary, rotation: 0)
                ]
            }
            let string =
                if let start = list.start { "\(start + index)." } else { Self.bullets[depth % Self.bullets.count] }
            let text = NSMutableAttributedString(
                attributedString: NativeText.plain(
                    string, style: NativeText.Style(role: .text, readingSize: readingSize, color: .textSecondary)))
            let font = NativeFont.reading(.text, at: readingSize)
            text.addAttribute(
                .font, value: NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular),
                range: NSRange(location: 0, length: text.length))
            let block = TextBlock(text, width: .greatestFiniteMagnitude, selectable: false)
            return [
                .text(block, origin: CGPoint(x: width - block.size.width, y: baseline - block.firstBaseline), clip: nil)
            ]
        }

        private static let bullets = ["•", "◦", "▪︎"]

        static func lineHeight(_ readingSize: ReadingSize) -> CGFloat {
            let font = NativeFont.reading(.text, at: readingSize)
            return ceil(font.ascender - font.descender + font.leading)
        }
    }
#endif
