#if os(macOS)
    import AppKit

    extension DiffCardContent.LineKind {
        /// The background of a row of the kind, nil for none.
        var background: NativeColor? {
            switch self {
            case .addition: .additionBackground
            case .removal: .removalBackground
            case .context, .gap: nil
            }
        }

        /// The sign a row of the kind shows before its text, and the one a copy takes, as a unified
        /// diff writes it.
        var sign: (shown: String, copied: String) {
            switch self {
            case .addition: ("+ ", "+")
            case .removal: ("\(Format.minus) ", "-")
            case .context: ("  ", " ")
            case .gap: ("", "")
            }
        }
    }

    /// DiffLayout lays out the body of a diff card (`ConversationLayouts.diffBody`): an excerpt under
    /// another, each its header, its well, the fold of a long one and its note.
    struct DiffLayout {
        let width: CGFloat
        let locale: Locale

        /// The monospaced font of the lines and their numbers.
        let font = NativeFont.style(.mono)
        /// The height of a row of the well, the gap of a diff around its line.
        private var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) + Spacing.hairline * 2 }
        /// The side padding of `CardBody.well`, which the backgrounds of the rows cross to reach its edges.
        private var wellPadding: CGFloat { Spacing.s }
        /// The mark of the gutter for the lines left out.
        private static let gapMark = "\u{22EF}"

        func layout(_ content: DiffCardContent) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            for (index, excerpt) in content.excerpts.enumerated() {
                if index > 0 { top += Spacing.m }
                let laid = self.excerpt(excerpt)
                result.append(laid.offset(down: top))
                top += laid.height
            }
            if content.isTruncated {
                if top > 0 { top += Spacing.s }
                let block = TextBlock(
                    NativeText.label(
                        ConversationLayouts.diffTruncation(locale: locale), style: .subtitle, color: .textSecondary),
                    width: width, selectable: false)
                result.items.append(.text(block, origin: CGPoint(x: 0, y: top), clip: nil))
                top += block.size.height
            }
            result.height = top
            return result
        }

        /// An excerpt: its header, its lines in the well and the fold of a long one, then its note.
        private func excerpt(_ excerpt: DiffCardContent.Excerpt) -> RowLayout {
            var result = header(excerpt)
            var top = result.height
            if !excerpt.lines.isEmpty {
                top += Spacing.xxs
                let well = CardBody.well(lines(excerpt.shownLines), width: width)
                result.append(well.offset(down: top))
                top += well.height
            }
            if let command = excerpt.foldCommand {
                let fold = CardBody.fold(
                    shown: ConversationLayouts.visibleDiffLines, total: excerpt.lines.count, unit: .lines,
                    isOpen: excerpt.showsAllLines, command: command, width: width, locale: locale)
                result.append(fold.offset(down: top))
                top += fold.height
            }
            if let note = excerpt.trimmedNote {
                top += Spacing.xs
                let block = TextBlock(NativeText.label(note, style: .text), width: width)
                result.items.append(.text(block, origin: CGPoint(x: 0, y: top), clip: nil))
                top += block.size.height
            }
            result.height = top
            return result
        }

        /// The line on top of an excerpt: the path, cut at its head, the grey word of its change,
        /// and the counts of the file at the end, in their colors. The path and its word take the
        /// click that opens the file, lit under the pointer.
        private func header(_ excerpt: DiffCardContent.Excerpt) -> RowLayout {
            let counts = [
                excerpt.added > 0 ? (Format.added(excerpt.added, locale: locale), NativeColor.addition) : nil,
                excerpt.removed > 0 ? (Format.removed(excerpt.removed, locale: locale), NativeColor.removal) : nil,
            ].compactMap { $0 }.map {
                TextBlock(NativeText.label($0.0, style: .subtitle, color: $0.1), width: width, selectable: false)
            }
            let countsWidth =
                counts.reduce(0) { $0 + $1.size.width } + CGFloat(max(counts.count - 1, 0)) * Spacing.xxs
            let word = excerpt.status.word(locale: locale).map {
                TextBlock(
                    NativeText.label($0, style: .subtitle, color: .textSecondary), width: width, maximumLines: 1,
                    selectable: false)
            }
            let wordWidth = word.map { $0.size.width + Spacing.s } ?? 0
            let countsRoom = counts.isEmpty ? 0 : countsWidth + Spacing.m
            let path = TextBlock(
                NativeText.label(excerpt.path, style: .mono), width: max(width - wordWidth - countsRoom, 1),
                maximumLines: 1, lineBreak: .byTruncatingHead)
            let height = ([path.size.height] + counts.map(\.size.height)).max() ?? 0
            var result = RowLayout(width: width, height: height)
            result.items.append(.text(path, origin: CGPoint(x: 0, y: (height - path.size.height) / 2), clip: nil))
            if let word {
                let origin = CGPoint(x: path.size.width + Spacing.s, y: (height - word.size.height) / 2)
                result.items.append(.text(word, origin: origin, clip: nil))
            }
            var left = width - countsWidth
            for block in counts {
                result.items.append(
                    .text(block, origin: CGPoint(x: left, y: (height - block.size.height) / 2), clip: nil))
                left += block.size.width + Spacing.xxs
            }
            if let command = excerpt.openCommand {
                // The fill under the pointer reaches a little past the text, so it does not touch it.
                let frame = CGRect(
                    x: -Spacing.xxs, y: 0, width: path.size.width + wordWidth + Spacing.xxs * 2, height: height)
                result.hits.append(
                    RowHit(
                        frame, action: .command(command),
                        label: ConversationLayouts.diffOpenLabel(excerpt.path, locale: locale), hoverFill: .fill))
            }
            return result
        }

        /// The lines of an excerpt as the inside of the well, each a row of a fixed height: its
        /// background from edge to edge of the well, its number in the gutter, its sign and its
        /// text, cut at the end of the row.
        private func lines(_ lines: [DiffCardContent.Line]) -> RowLayout {
            let inner = max(width - wellPadding * 2, 1)
            var result = RowLayout(width: inner, height: CGFloat(lines.count) * lineHeight)
            for (index, line) in lines.enumerated() {
                guard let color = line.kind.background else { continue }
                let frame = CGRect(
                    x: -wellPadding, y: CGFloat(index) * lineHeight, width: inner + wellPadding * 2, height: lineHeight)
                result.items.append(.fill(frame, radius: 0, color: color))
            }
            let texts = self.texts(lines)
            // The gutter grows past its width for the numbers of a long file, which it never cuts.
            let gutter = max(Size.gutter, TextBlock(texts.numbers, width: inner, selectable: false).usedWidth)
            let textLeft = gutter + Spacing.s
            result.items.append(
                .text(TextBlock(texts.numbers, width: gutter, selectable: false), origin: .zero, clip: nil))
            result.items.append(
                .text(
                    TextBlock(texts.lines, width: max(inner - textLeft, 1)), origin: CGPoint(x: textLeft, y: 0),
                    clip: nil))
            return result
        }

        /// The numbers and the lines of an excerpt, one line a paragraph of the height of a row,
        /// each cut to its first line.
        private func texts(
            _ lines: [DiffCardContent.Line]
        ) -> (numbers: NSAttributedString, lines: NSAttributedString) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            paragraph.lineBreakMode = .byTruncatingTail
            let right = paragraph.mutableCopy() as? NSMutableParagraphStyle ?? paragraph
            right.alignment = .right
            let secondary: [NSAttributedString.Key: Any] = [
                .font: font, .paragraphStyle: right, .foregroundColor: NativeColor.textSecondary.nsColor,
            ]
            let primary: [NSAttributedString.Key: Any] = [
                .font: font, .paragraphStyle: paragraph, .foregroundColor: NativeColor.textPrimary.nsColor,
            ]
            let numbers = NSMutableAttributedString()
            let texts = NSMutableAttributedString()
            for (index, line) in lines.enumerated() {
                let end = index == lines.count - 1 ? "" : "\n"
                let number = line.kind == .gap ? Self.gapMark : line.number.map(String.init) ?? ""
                numbers.append(NSAttributedString(string: number + end, attributes: secondary))
                let sign = line.kind.sign
                if !sign.shown.isEmpty {
                    var signed = primary
                    signed[SelectionText.copiedAs] = sign.copied
                    texts.append(NSAttributedString(string: sign.shown, attributes: signed))
                }
                texts.append(NSAttributedString(string: line.text + end, attributes: primary))
            }
            return (numbers, texts)
        }
    }
#endif
