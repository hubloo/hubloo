#if os(macOS)
    import AppKit

    /// CodeTourListLayout lays out the list of the steps of a code tour: a line per step, which a
    /// click opens.
    struct CodeTourListLayout {
        let content: CodeTourCardContent
        let width: CGFloat
        let locale: Locale

        /// The share of the width the name of a file takes at most.
        private static let fileShare: CGFloat = 0.35

        init(_ content: CodeTourCardContent, width: CGFloat, locale: Locale) {
            self.content = content
            self.width = width
            self.locale = locale
        }

        func layout() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let numbers = content.steps.indices.map { index in
                TextBlock(
                    NativeText.label(
                        String(index + 1), style: .text, color: index == content.current ? .textPrimary : .textSecondary
                    ), width: width, maximumLines: 1, selectable: false)
            }
            let column = numbers.map(\.size.width).max() ?? 0
            let titleLeft = column + Spacing.s
            var top: CGFloat = 0
            var spoken: [String] = []
            for (index, step) in content.steps.enumerated() {
                let isCurrent = index == content.current
                let file = TextBlock(
                    NativeText.label(step.fileName, style: .mono, color: .textSecondary),
                    width: max(width * Self.fileShare, 1), maximumLines: 1, lineBreak: .byTruncatingMiddle,
                    selectable: false)
                let title = TextBlock(
                    NativeText.label(step.title, style: .text, weight: isCurrent ? .semibold : nil),
                    width: max(width - titleLeft - file.size.width - Spacing.m, 1), maximumLines: 1,
                    lineBreak: .byTruncatingTail, selectable: false)
                let rowTop = top + Spacing.xxs
                let baseline = rowTop + title.firstBaseline
                let number = numbers[index]
                result.items += [
                    .text(
                        number, origin: CGPoint(x: column - number.size.width, y: baseline - number.firstBaseline),
                        clip: nil),
                    .text(title, origin: CGPoint(x: titleLeft, y: rowTop), clip: nil),
                    .text(
                        file, origin: CGPoint(x: width - file.size.width, y: baseline - file.firstBaseline), clip: nil),
                ]
                let height = title.size.height + Spacing.xxs * 2
                let line = AccessibilityText.sentence([
                    String(index + 1), step.title, step.fileName,
                    isCurrent
                        ? LocalizedStringResource("current step", table: "CardCodeTour", bundle: #bundle)
                            .string(in: locale) : nil,
                ])
                let frame = CGRect(x: -Spacing.xs, y: top, width: width + Spacing.xs, height: height)
                result.hits.append(
                    RowHit(frame, action: .command(CodeTourCommand.step(index)), label: line, hoverFill: .fill))
                spoken.append(line)
                top += height
            }
            result.height = top
            result.accessibilityLabel = spoken.joined(separator: "\n")
            return result
        }
    }
#endif
