#if os(macOS)
    import AppKit

    /// ViewLayout lays out the nodes of a view, counting its folded lists as it meets them, and
    /// writes what VoiceOver reads of each line it draws.
    struct ViewLayout {
        let unfolded: Set<Int>
        let locale: Locale
        /// The index the next folded list takes.
        var nextList = 0
        /// What VoiceOver reads, a line each.
        var spoken: [String] = []

        init(unfolded: Set<Int>, locale: Locale) {
            self.unfolded = unfolded
            self.locale = locale
        }

        /// The height of a line: its text or its icon, whichever is taller, with the room of a row
        /// of the inspector above and below.
        static var lineHeight: CGFloat {
            max(ceil(NativeFont.style(.text).boundingRectForFont.height), IconSize.medium.points) + Spacing.inset * 2
        }

        /// Children one under the other, gap between two blocks; the lines of a list follow one
        /// another without one. The rows keep a column for their icons when any of them has one, so
        /// their texts start at the same place.
        mutating func children(_ nodes: [ViewCardContent.Node], width: CGFloat, gap: CGFloat) -> RowLayout {
            let column = ViewColumn(nodes, width: width)
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            for (index, node) in nodes.enumerated() {
                if index > 0, !(node.isLine && nodes[index - 1].isLine) { top += gap }
                let laid = self.node(node, column: column, width: width)
                result.append(laid.offset(down: top))
                top += laid.height
            }
            result.height = top
            return result
        }

        private mutating func node(_ node: ViewCardContent.Node, column: ViewColumn, width: CGFloat) -> RowLayout {
            switch node {
            case .section(let section): self.section(section, width: width)
            case .row(let row): self.row(row, column: column, width: width)
            case .progress(let progress): self.progress(progress, column: column, width: width)
            case .folded(let list): folded(list, width: width)
            case .status(let status): self.status(status, width: width)
            case .diff(let diff): self.diff(diff, width: width)
            case .tile(let tile): self.tile(tile, width: width)
            case .link(let link): self.link(link, width: width)
            case .stack(let nodes): children(nodes, width: width, gap: Spacing.xs)
            case .columns(let columns): self.columns(columns, width: width)
            }
        }

        // MARK: - Blocks

        private mutating func section(_ section: ViewCardContent.Section, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            let trailing = section.trailing.map { text in
                TextBlock(
                    NativeText.label(text, style: .subtitle, color: .textSecondary), width: width * ViewColumn.share,
                    maximumLines: 1, lineBreak: .byTruncatingTail)
            }
            let trailingRoom = trailing.map { $0.size.width + Spacing.s } ?? 0
            if let title = section.title {
                let text =
                    section.link.map { CardBody.link(title, url: $0, style: .heading) }
                    ?? NativeText.label(title, style: .heading)
                let block = TextBlock(text, width: max(width - trailingRoom, 1))
                result.items.append(.text(block, origin: .zero, clip: nil))
                if let trailing {
                    let baseline = block.firstBaseline - trailing.firstBaseline
                    let origin = CGPoint(x: width - trailing.size.width, y: baseline)
                    result.items.append(.text(trailing, origin: origin, clip: nil))
                }
                top = block.size.height + Spacing.xxxs
            } else if let trailing {
                result.items.append(
                    .text(trailing, origin: CGPoint(x: width - trailing.size.width, y: 0), clip: nil))
                top = trailing.size.height + Spacing.xxxs
            }
            let heading = AccessibilityText.sentence([section.title, section.trailing])
            if !heading.isEmpty { spoken.append(heading) }
            let laid = children(section.children, width: width, gap: Spacing.xs)
            result.append(laid.offset(down: top))
            result.height = top + laid.height
            return result
        }

        private mutating func folded(_ list: ViewCardContent.FoldedList, width: CGFloat) -> RowLayout {
            let index = nextList
            nextList += 1
            let isUnfolded = unfolded.contains(index)
            let fold = ListFold(count: list.children.count, limit: max(list.visibleCount, 1), isExpanded: isUnfolded)
            let shown = Array(list.children.prefix(fold.visibleCount))
            var result = children(shown, width: width, gap: Spacing.xs)
            // The lists the fold hides keep their indices.
            nextList += list.children.dropFirst(fold.visibleCount).foldedLists
            guard fold.isFoldable else { return result }
            let label = list.moreLabel.map(FoldLabel.text) ?? .count
            let title = label.title(hiddenCount: fold.hiddenCount, isExpanded: isUnfolded, locale: locale)
            let left = ViewColumn(list.children, width: width).textLeft
            let height = Self.lineHeight
            let block = TextBlock(
                NativeText.label(title, style: .text, color: .textSecondary), width: max(width - left, 1),
                maximumLines: 1, lineBreak: .byTruncatingTail, selectable: false)
            let top = result.height
            result.items.append(
                .text(block, origin: CGPoint(x: left, y: top + (height - block.size.height) / 2), clip: nil))
            let chevron = CGRect(
                x: left + block.size.width + Spacing.xxs, y: top, width: IconSize.small.points, height: height)
            result.items.append(
                .symbol(
                    isUnfolded ? .chevronUp : .chevronDown, frame: chevron, size: .small, color: .textSecondary,
                    rotation: 0))
            let frame = CGRect(x: 0, y: top, width: min(chevron.maxX + Spacing.xxs, width), height: height)
            result.hits.append(
                RowHit(
                    frame, action: .command(ConversationLayouts.viewFoldCommand(index)), label: title,
                    hoverFill: .fill, isExpanded: isUnfolded))
            result.height = top + height
            return result
        }

        private mutating func columns(_ columns: ViewCardContent.Columns, width: CGFloat) -> RowLayout {
            let count = CGFloat(max(columns.children.count, 1))
            let gap = Spacing.m
            let share = max((width - gap * (count - 1)) / count, 1)
            var result = RowLayout(width: width, height: 0)
            var laid: [RowLayout] = []
            var spokenLine: [String] = []
            for child in columns.children {
                // The columns are read as one line, as they stand.
                let before = spoken.count
                laid.append(children([child], width: share, gap: 0))
                spokenLine += spoken[before...]
                spoken.removeSubrange(before...)
            }
            let height = laid.map(\.height).max() ?? 0
            for (index, column) in laid.enumerated() {
                let left = (share + gap) * CGFloat(index)
                if columns.divided, index > 0 {
                    let rule = CGRect(
                        x: left - gap / 2 - Spacing.hairline / 2, y: Spacing.inset, width: Spacing.hairline,
                        height: max(height - Spacing.inset * 2, 0))
                    result.items.append(.fill(rule, radius: 0, color: .separator))
                }
                result.append(column.offset(right: left))
            }
            let line = spokenLine.joined(separator: ", ")
            if !line.isEmpty { spoken.append(line) }
            result.height = height
            return result
        }

        private mutating func tile(_ tile: ViewCardContent.Tile, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let label = TextBlock(
                NativeText.label(tile.label, style: .subtitle, color: .textSecondary), width: width, maximumLines: 1,
                lineBreak: .byTruncatingTail)
            result.items.append(.text(label, origin: .zero, clip: nil))
            let figure = NSMutableAttributedString(
                attributedString: NativeText.label(tile.value, style: .text, weight: .semibold))
            if let unit = tile.unit {
                figure.append(NativeText.label(" \(unit)", style: .subtitle, color: .textSecondary))
            }
            let value = TextBlock(figure, width: width, maximumLines: 1, lineBreak: .byTruncatingTail)
            var top = label.size.height + Spacing.xxxs
            result.items.append(.text(value, origin: CGPoint(x: 0, y: top), clip: nil))
            top += value.size.height
            if let fraction = tile.fraction {
                top += Spacing.xxs
                result.items += Self.bar(fraction, color: .accent, frame: CGRect(x: 0, y: top, width: width, height: 0))
                top += Size.bar
            }
            spoken.append(AccessibilityText.sentence([tile.label, figure.string]))
            result.height = top
            return result
        }
    }

    // MARK: - Lines

    extension ViewLayout {
        private mutating func row(_ row: ViewCardContent.Row, column: ViewColumn, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let top = Spacing.inset
            let trailing = rowTrailing(row, width: width)
            let left = column.textLeft
            let text = NSMutableAttributedString()
            if let code = row.code {
                text.append(NativeText.label(code, style: .mono, color: .textSecondary))
                if !row.text.isEmpty { text.append(NativeText.label(" ", style: .text)) }
            }
            let style: TextStyle = row.mono ? .mono : .text
            let color: NativeColor = row.muted ? .textSecondary : .textPrimary
            if !row.text.isEmpty {
                text.append(
                    row.link.map { CardBody.link(row.text, url: $0, style: style, color: color) }
                        ?? NativeText.label(row.text, style: style, color: color))
            }
            let room = max(width - left - (trailing.map { $0.size.width + Spacing.s } ?? 0), 1)
            let block = TextBlock(text, width: room)
            result.items.append(.text(block, origin: CGPoint(x: left, y: top), clip: nil))
            let baseline = top + block.firstBaseline
            if let trailing {
                let origin = CGPoint(x: width - trailing.size.width, y: baseline - trailing.firstBaseline)
                result.items.append(.text(trailing, origin: origin, clip: nil))
            }
            if let leading = row.leading {
                result.items += Self.icon(leading, baseline: baseline)
            }
            let trailingBottom = trailing.map { baseline - top - $0.firstBaseline + $0.size.height } ?? 0
            let bottom = max(block.size.height, trailingBottom)
            result.height = max(top + bottom + Spacing.inset, Self.lineHeight)
            spoken.append(
                AccessibilityText.sentence(
                    [
                        row.leading?.state?.label(in: locale), text.string, row.value,
                        row.valueTone?.spokenName(locale: locale),
                        row.diff.flatMap {
                            AccessibilityText.diff(added: $0.added, removed: $0.removed, locale: locale)
                        },
                    ]))
            return result
        }

        /// The value and the change at the end of a row, nil for neither.
        private func rowTrailing(_ row: ViewCardContent.Row, width: CGFloat) -> TextBlock? {
            let text = NSMutableAttributedString()
            if let value = row.value {
                text.append(NativeText.label(value, style: .text, color: row.valueTone?.textColor ?? .textSecondary))
            }
            if let diff = row.diff {
                let change = Self.diffText(diff, locale: locale)
                if text.length > 0, change.length > 0 { text.append(NativeText.label(" ", style: .text)) }
                text.append(change)
            }
            guard text.length > 0 else { return nil }
            return TextBlock(text, width: width * ViewColumn.share, maximumLines: 1, lineBreak: .byTruncatingTail)
        }

        private mutating func progress(
            _ progress: ViewCardContent.Progress, column: ViewColumn, width: CGFloat
        ) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let value = progress.value ?? Format.percent(progress.fraction, locale: locale)
            let label = TextBlock(
                NativeText.label(progress.label, style: .text), width: column.labelWidth, maximumLines: 1,
                lineBreak: .byTruncatingTail)
            let figure = TextBlock(
                NativeText.label(value, style: .text, color: .textSecondary), width: column.valueWidth,
                maximumLines: 1, lineBreak: .byTruncatingTail)
            let height = Self.lineHeight
            let labelTop = (height - label.size.height) / 2
            let baseline = labelTop + label.firstBaseline
            result.items.append(.text(label, origin: CGPoint(x: 0, y: labelTop), clip: nil))
            result.items.append(
                .text(
                    figure, origin: CGPoint(x: width - figure.size.width, y: baseline - figure.firstBaseline),
                    clip: nil))
            let barLeft = column.labelWidth + Spacing.s
            let barRight = width - column.valueWidth - Spacing.s
            if barRight > barLeft {
                let middle = baseline - NativeFont.style(.text).capHeight / 2
                let frame = CGRect(x: barLeft, y: middle - Size.bar / 2, width: barRight - barLeft, height: 0)
                result.items += Self.bar(progress.fraction, color: progress.tone?.barColor ?? .accent, frame: frame)
            }
            result.height = height
            spoken.append(
                AccessibilityText.sentence([progress.label, value, progress.tone?.spokenName(locale: locale)]))
            return result
        }

        private mutating func status(_ status: ActivityStatus, width: CGFloat) -> RowLayout {
            let height = Self.lineHeight
            let side = IconSize.medium.points
            let frame = CGRect(x: 0, y: (height - side) / 2, width: IconSize.medium.slot, height: side)
            spoken.append(status.label(in: locale))
            return RowLayout(width: width, height: height, items: Self.stateIcon(status, in: frame))
        }

        private mutating func diff(_ diff: ViewCardContent.Diff, width: CGFloat) -> RowLayout {
            let text = Self.diffText(diff, locale: locale)
            guard text.length > 0 else { return .empty(width: width) }
            let block = TextBlock(text, width: width, maximumLines: 1)
            let height = Self.lineHeight
            if let words = AccessibilityText.diff(added: diff.added, removed: diff.removed, locale: locale) {
                spoken.append(words)
            }
            return RowLayout(
                width: width, height: height,
                items: [.text(block, origin: CGPoint(x: 0, y: (height - block.size.height) / 2), clip: nil)])
        }

        private mutating func link(_ link: ViewCardContent.Link, width: CGFloat) -> RowLayout {
            let block = TextBlock(CardBody.link(link.label, url: link.url, style: .text), width: width)
            spoken.append(link.label)
            return RowLayout(
                width: width, height: max(block.size.height + Spacing.inset * 2, Self.lineHeight),
                items: [.text(block, origin: CGPoint(x: 0, y: Spacing.inset), clip: nil)])
        }

        // MARK: - Pieces

        /// The icon of a row, its middle on the middle of the capitals of the first line.
        private static func icon(_ leading: ViewCardContent.Leading, baseline: CGFloat) -> [DrawItem] {
            let side = IconSize.medium.points
            let middle = baseline - NativeFont.style(.text).capHeight / 2
            let frame = CGRect(x: 0, y: middle - side / 2, width: IconSize.medium.slot, height: side)
            switch leading {
            case .status(let status):
                return stateIcon(status, in: frame)
            case .symbol(let symbol):
                return [.symbol(symbol, frame: frame, size: .medium, color: .textSecondary, rotation: 0)]
            }
        }

        /// The icon of a state in frame: what runs turns as a running tool of the transcript does, a
        /// small grey spinner; any other state is its symbol.
        private static func stateIcon(_ status: ActivityStatus, in frame: CGRect) -> [DrawItem] {
            if status == .working {
                let spinner = frame.insetBy(dx: 0, dy: (frame.height - IconSize.small.points) / 2)
                return [.spinner(spinner, color: .textSecondary)]
            }
            return ConversationLayouts.statusItem(status, in: frame).map { [$0] } ?? []
        }

        /// A thin bar filled to fraction in color, across the width of frame from its top: a dot at
        /// least, so a little progress still shows.
        private static func bar(_ fraction: Double, color: NativeColor, frame: CGRect) -> [DrawItem] {
            let track = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: Size.bar)
            let clamped = fraction.isFinite ? min(max(fraction, 0), 1) : 0
            var items: [DrawItem] = [.fill(track, radius: Size.bar / 2, color: .strongFill)]
            if clamped > 0 {
                var filled = track
                filled.size.width = max(track.width * clamped, Size.bar)
                items.append(.fill(filled, radius: Size.bar / 2, color: color))
            }
            return items
        }

        /// "+48 −24" in the colors of a diff, a side at zero left out.
        private static func diffText(_ diff: ViewCardContent.Diff, locale: Locale) -> NSAttributedString {
            let text = NSMutableAttributedString()
            if diff.added > 0 {
                text.append(NativeText.label(Format.added(diff.added, locale: locale), style: .text, color: .addition))
            }
            if diff.removed > 0 {
                if text.length > 0 { text.append(NativeText.label(" ", style: .text)) }
                text.append(
                    NativeText.label(Format.removed(diff.removed, locale: locale), style: .text, color: .removal))
            }
            return text
        }
    }
#endif
