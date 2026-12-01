#if os(macOS)
    import AppKit

    extension ConversationLayouts {
        /// The lines an unfolded diff shows before "Afficher les N lignes".
        public static let visibleDiffLines = 20

        /// The command that opens or closes the diff of a file card.
        public static let toggleFileCommand = "file/toggle"
        /// The command that shows every line of the diff, or its first ones again.
        public static let toggleAllLinesCommand = "file/all-lines"

        /// The card of a file: a header with a chevron, the path and the size of the change, and
        /// under it, while it is open, the diff.
        public static func file(_ file: FileDiff, isExpanded: Bool, showsAllLines: Bool, width: CGFloat) -> RowLayout {
            let inset = Spacing.inset
            var result = fileHeader(file, isExpanded: isExpanded, width: width)
            var bottom = result.height
            if isExpanded, !file.lines.isEmpty {
                let well = diff(file, showsAllLines: showsAllLines, width: width - inset * 2)
                result.append(well.offset(right: inset, down: bottom))
                bottom += well.height
            }
            let group = CGRect(x: 0, y: 0, width: width, height: bottom + inset)
            result.items.insert(.fill(group, radius: Radius.card, color: .surfaceSecondary), at: 0)
            result.height = group.height
            return result
        }

        /// The header of a file card, whose height is where it ends.
        private static func fileHeader(_ file: FileDiff, isExpanded: Bool, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let inset = Spacing.inset
            let (stats, tag) = headerLabels(of: file, width: width)
            let statsWidth = stats.reduce(0) { $0 + $1.size.width } + CGFloat(max(stats.count - 1, 0)) * Spacing.xxs
            let tagWidth = tag.map { $0.size.width + Spacing.xs * 2 + Spacing.s } ?? 0
            let iconsWidth = IconSize.small.points + Spacing.s + IconSize.medium.points + Spacing.s
            let pathWidth = max(width - inset * 2 - Spacing.sm * 2 - iconsWidth - tagWidth - Spacing.s - statsWidth, 1)
            let path = TextBlock(
                NativeText.label(file.path, style: .mono), width: pathWidth, maximumLines: 1,
                lineBreak: .byTruncatingHead)
            let header = CGRect(
                x: inset, y: inset, width: width - inset * 2,
                height: max(path.size.height, IconSize.medium.points) + Spacing.xs * 2)
            let chevron = CGRect(
                x: inset + Spacing.sm, y: header.minY, width: IconSize.small.points, height: header.height)
            let document = CGRect(
                x: chevron.maxX + Spacing.s, y: header.minY, width: IconSize.medium.points, height: header.height)
            result.items += [
                .symbol(
                    .chevronDown, frame: chevron, size: .small, color: .textSecondary, rotation: isExpanded ? 0 : -90),
                .symbol(.document, frame: document, size: .medium, color: .textSecondary, rotation: 0),
                .text(
                    path, origin: CGPoint(x: document.maxX + Spacing.s, y: header.midY - path.size.height / 2),
                    clip: nil),
            ]
            if let tag {
                let pill = CGRect(
                    x: document.maxX + Spacing.s + path.size.width + Spacing.s, y: header.midY - tag.size.height / 2,
                    width: tag.size.width + Spacing.xs * 2, height: tag.size.height)
                result.items.append(.fill(pill, radius: Radius.tight, color: .fill))
                result.items.append(.text(tag, origin: CGPoint(x: pill.minX + Spacing.xs, y: pill.minY), clip: nil))
            }
            var statLeft = header.maxX - Spacing.sm - statsWidth
            for block in stats {
                let origin = CGPoint(x: statLeft, y: header.midY - block.size.height / 2)
                result.items.append(.text(block, origin: origin, clip: nil))
                statLeft += block.size.width + Spacing.xxs
            }
            let label = AccessibilityText.file(
                path: file.path, tag: file.tag, added: file.counts.added, removed: file.counts.removed)
            result.hits.append(
                RowHit(header, action: .command(toggleFileCommand), label: label, isExpanded: isExpanded))
            result.height = header.maxY
            return result
        }

        /// The counts of the change of a file and its tag, grey labels of its header.
        private static func headerLabels(of file: FileDiff, width: CGFloat) -> (stats: [TextBlock], tag: TextBlock?) {
            let stats = [
                file.counts.added > 0 ? (Format.added(file.counts.added), NativeColor.addition) : nil,
                file.counts.removed > 0 ? (Format.removed(file.counts.removed), NativeColor.removal) : nil,
            ].compactMap { $0 }.map {
                TextBlock(NativeText.label($0.0, style: .subtitle, color: $0.1), width: width, selectable: false)
            }
            let tag = file.tag.map {
                TextBlock(
                    NativeText.label($0, style: .subtitle, color: .textSecondary), width: width, selectable: false)
            }
            return (stats, tag)
        }

        /// The diff of a file card in its well: a line a row on the background of its kind, the
        /// numbers in a gutter, the first lines of a long diff until it is asked whole.
        private static func diff(_ file: FileDiff, showsAllLines: Bool, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let shown = showsAllLines ? file.lines : Array(file.lines.prefix(visibleDiffLines))
            let font = NativeFont.style(.mono)
            let lineHeight = ceil(font.ascender - font.descender + font.leading) + Spacing.hairline * 2
            let top = Spacing.xs
            for (index, line) in shown.enumerated() {
                guard let color = background(of: line.kind) else { continue }
                let frame = CGRect(x: 0, y: top + CGFloat(index) * lineHeight, width: width, height: lineHeight)
                result.items.append(.fill(frame, radius: 0, color: color))
            }
            let gutterLeft = Spacing.m
            let textLeft = gutterLeft + Size.gutter + Spacing.s
            let texts = diffTexts(shown, font: font, lineHeight: lineHeight)
            result.items.append(
                .text(
                    TextBlock(texts.numbers, width: Size.gutter, selectable: false),
                    origin: CGPoint(x: gutterLeft, y: top), clip: nil))
            result.items.append(
                .text(
                    TextBlock(texts.lines, width: max(width - textLeft - Spacing.m, 1)),
                    origin: CGPoint(x: textLeft, y: top), clip: nil))
            var bottom = top + CGFloat(shown.count) * lineHeight
            if file.lines.count > visibleDiffLines {
                let footer = FoldFooterLayout(
                    title: ContentFold.title(lineCount: file.lines.count, isExpanded: showsAllLines),
                    isExpanded: showsAllLines)
                let laid = footer.layout(at: CGPoint(x: Spacing.m, y: bottom + Spacing.xxxs))
                result.items += laid.items
                result.hits.append(RowHit(laid.frame, action: .command(toggleAllLinesCommand), label: footer.title))
                bottom = laid.frame.maxY
            }
            bottom += Spacing.xs
            let well = CGRect(x: 0, y: 0, width: width, height: bottom)
            result.items.insert(.fill(well, radius: Radius.well, color: .surfaceWell), at: 0)
            result.height = bottom
            return result
        }

        private static func background(of kind: DiffLine.Kind) -> NativeColor? {
            switch kind {
            case .addition: .additionBackground
            case .removal: .removalBackground
            case .context, .hunk: nil
            }
        }

        /// The numbers and the lines of a diff, one line a paragraph of a fixed height, each cut to
        /// its first line.
        private static func diffTexts(_ lines: [DiffLine], font: NSFont, lineHeight: CGFloat) -> (
            numbers: NSAttributedString, lines: NSAttributedString
        ) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            paragraph.lineBreakMode = .byTruncatingTail
            let right = paragraph.mutableCopy() as? NSMutableParagraphStyle ?? paragraph
            right.alignment = .right
            let secondary: [NSAttributedString.Key: Any] = [
                .font: font, .paragraphStyle: paragraph, .foregroundColor: NativeColor.textSecondary.nsColor,
            ]
            let primary: [NSAttributedString.Key: Any] = [
                .font: font, .paragraphStyle: paragraph, .foregroundColor: NativeColor.textPrimary.nsColor,
            ]
            let numbers = NSMutableAttributedString()
            let texts = NSMutableAttributedString()
            for (index, line) in lines.enumerated() {
                let end = index == lines.count - 1 ? "" : "\n"
                let number = line.kind == .hunk ? "" : line.number.map(String.init) ?? ""
                numbers.append(NSAttributedString(string: number + end, attributes: secondary))
                // A copy takes the sign as a unified diff writes it: "+", "-" or a space.
                let (sign, copied) =
                    switch line.kind {
                    case .addition: ("+ ", "+")
                    case .removal: ("\(Format.minus) ", "-")
                    case .context: ("  ", " ")
                    case .hunk: ("", "")
                    }
                let attributes = line.kind == .hunk ? secondary : primary
                if !sign.isEmpty {
                    var signAttributes = attributes
                    signAttributes[SelectionText.copiedAs] = copied
                    texts.append(NSAttributedString(string: sign, attributes: signAttributes))
                }
                texts.append(NSAttributedString(string: line.text + end, attributes: attributes))
            }
            numbers.addAttribute(.paragraphStyle, value: right, range: NSRange(location: 0, length: numbers.length))
            return (numbers, texts)
        }
    }
#endif
