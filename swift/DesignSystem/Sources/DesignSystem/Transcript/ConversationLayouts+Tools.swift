#if os(macOS)
    import AppKit

    extension ConversationLayouts {
        /// A line of a tool: what it says, whether it is open, and the height of its open detail,
        /// which stands in a slot of its own.
        public struct ToolLine: Sendable {
            public var id: String
            public var content: ToolRowContent
            public var isOpen: Bool
            public var detailHeight: CGFloat

            public init(id: String, content: ToolRowContent, isOpen: Bool, detailHeight: CGFloat) {
                self.id = id
                self.content = content
                self.isOpen = isOpen
                self.detailHeight = detailHeight
            }
        }

        /// The command that opens or closes the detail of a line.
        public static func toggleCommand(_ id: String) -> String { "tool/toggle/\(id)" }

        /// The command that folds or unfolds a long block of tool lines.
        public static let toggleToolFoldCommand = "tool/fold"

        /// The key of the slot of the open detail of a line.
        public static func detailSlot(_ id: String) -> String { "tool/detail/\(id)" }

        /// Consecutive small actions, one line each, the detail of an open one under it, ending on
        /// the line that folds or unfolds a long block when given. The room above and below sets the
        /// block apart from the text of the agent around it.
        public static func tools(_ lines: [ToolLine], fold: ToolFold? = nil, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top = Spacing.xs
            for (index, line) in lines.enumerated() {
                if index > 0 { top += Spacing.xxxs }
                let laid = toolLine(line.content, width: width)
                let frame = CGRect(x: 0, y: top, width: width, height: laid.height)
                if line.isOpen { result.items.append(.fill(frame, radius: Radius.tight, color: .fill)) }
                result.append(laid.offset(down: top))
                result.hits.append(
                    RowHit(
                        frame, action: .command(toggleCommand(line.id)), label: AccessibilityText.tool(line.content),
                        hoverFill: line.isOpen ? nil : .fill, isExpanded: line.isOpen))
                top = frame.maxY
                if line.isOpen, line.detailHeight > 0 {
                    top += Spacing.xxxs
                    result.slots.append(
                        RowSlot(
                            key: detailSlot(line.id),
                            frame: CGRect(x: 0, y: top, width: width, height: line.detailHeight)
                        ))
                    top += line.detailHeight
                }
            }
            if let fold {
                if !lines.isEmpty { top += Spacing.xxxs }
                let laid = foldLine(fold, width: width)
                let frame = CGRect(x: 0, y: top, width: width, height: laid.height)
                result.append(laid.offset(down: top))
                result.hits.append(
                    RowHit(
                        frame, action: .command(toggleToolFoldCommand), label: AccessibilityText.toolFold(fold),
                        hoverFill: .fill, isExpanded: fold.isUnfolded))
                top = frame.maxY
            }
            result.height = top + Spacing.xs
            return result
        }

        /// The icon of the outcome of a tool: a spinner while it runs, a red cross once it failed.
        private static func outcomeItem(_ outcome: ToolResult, in rect: CGRect) -> DrawItem {
            switch outcome {
            case .running:
                .spinner(rect.insetBy(dx: 0, dy: (rect.height - IconSize.small.points) / 2), color: .textSecondary)
            case .failed: .symbol(.failed, frame: rect, size: .medium, color: .danger, rotation: 0)
            }
        }

        /// The height of a line of a block of tools, its icon or its text, whichever is taller.
        private static var toolLineHeight: CGFloat {
            max(ceil(NativeFont.style(.heading).boundingRectForFont.height), IconSize.medium.points) + Spacing.xxs * 2
        }

        /// Where the label of a line starts, past the slot of its icon.
        private static var toolLabelLeft: CGFloat {
            Spacing.sm + IconSize.medium.slot + Spacing.xs
        }

        private static func greyLabel(_ string: String, style: TextStyle = .heading) -> NSAttributedString {
            NativeText.label(string, style: style, color: .textSecondary, weight: .regular)
        }

        /// What follows the label of a tool: the icon of its outcome, then its clock while it runs.
        private struct Outcome {
            let result: ToolResult?
            let clock: RunningClock?
            let clockWidth: CGFloat

            /// The outcome of content, the label keeping room of its own.
            init(_ content: ToolRowContent, room: CGFloat) {
                result = content.result
                let iconWidth = result == nil ? 0 : IconSize.medium.points + Spacing.xs
                let fitting = ConversationLayouts.fittingClock(
                    content.result == .running ? content.clock : nil, room: room - iconWidth, gap: Spacing.xs)
                clock = fitting?.clock
                clockWidth = fitting?.width ?? 0
            }

            /// The room it keeps after the label.
            var width: CGFloat {
                (result == nil ? 0 : IconSize.medium.points + Spacing.xs) + (clock == nil ? 0 : clockWidth + Spacing.xs)
            }

            /// What it draws, from left, in a line of height.
            func items(left: CGFloat, height: CGFloat) -> [DrawItem] {
                guard let result else { return [] }
                let icon = CGRect(x: left, y: 0, width: IconSize.medium.points, height: height)
                guard let clock else { return [outcomeItem(result, in: icon)] }
                let room = CGRect(x: icon.maxX + Spacing.xs, y: 0, width: clockWidth, height: height)
                return [outcomeItem(result, in: icon), .clock(clock, frame: room, color: .textSecondary)]
            }
        }

        private static func toolLine(_ content: ToolRowContent, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let padding = Spacing.sm
            let height = toolLineHeight
            let icon = CGRect(x: padding, y: 0, width: IconSize.medium.slot, height: height)
            result.items.append(
                .symbol(content.kind.symbol, frame: icon, size: .medium, color: .textSecondary, rotation: 0))
            var left = toolLabelLeft
            var trailing: [TextBlock] = []
            var leading: [TextBlock] = []
            if let verb = content.verb {
                leading.append(TextBlock(greyLabel(verb), width: width, selectable: false))
            }
            if let count = content.count {
                trailing.append(TextBlock(greyLabel("· \(count)"), width: width, selectable: false))
            }
            let fixed =
                leading.reduce(0) { $0 + $1.size.width + Spacing.xxs }
                + trailing.reduce(0) { $0 + $1.size.width + Spacing.xxs }
            let outcome = Outcome(content, room: width - left - padding - fixed)
            let subjectWidth = max(width - left - padding - fixed - outcome.width, 1)
            let subject = TextBlock(
                greyLabel(content.subject, style: content.mono ? .mono : .heading), width: subjectWidth,
                maximumLines: 1, lineBreak: .byTruncatingMiddle, selectable: false)
            for block in leading + [subject] + trailing {
                result.items.append(
                    .text(block, origin: CGPoint(x: left, y: (height - block.size.height) / 2), clip: nil))
                left += block.size.width + Spacing.xxs
            }
            result.items += outcome.items(left: left - Spacing.xxs + Spacing.xs, height: height)
            result.height = height
            return result
        }

        /// The line that ends a long block: its label in the column of the subjects above, the action
        /// folded away it names with its outcome, then a chevron that says which way a click goes.
        private static func foldLine(_ fold: ToolFold, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let height = toolLineHeight
            var left = toolLabelLeft
            let label = TextBlock(greyLabel(fold.label), width: width, selectable: false)
            var blocks = [label]
            if let subject = fold.subject {
                // The dot leads the subject in one text, as it leads the count of a line, so
                // VoiceOver reads the two as one.
                let named = NSMutableAttributedString(attributedString: greyLabel("· "))
                named.append(greyLabel(subject, style: fold.mono ? .mono : .heading))
                let icons =
                    (fold.result == nil ? 0 : IconSize.medium.points + Spacing.xs) + IconSize.small.points + Spacing.xs
                let room = width - left - Spacing.sm - icons - label.size.width - Spacing.xxs
                blocks.append(
                    TextBlock(
                        named, width: max(room, 1), maximumLines: 1, lineBreak: .byTruncatingMiddle, selectable: false))
            }
            for block in blocks {
                result.items.append(
                    .text(block, origin: CGPoint(x: left, y: (height - block.size.height) / 2), clip: nil))
                left += block.size.width + Spacing.xxs
            }
            if let outcome = fold.result {
                let rect = CGRect(
                    x: left - Spacing.xxs + Spacing.xs, y: 0, width: IconSize.medium.points, height: height)
                result.items.append(outcomeItem(outcome, in: rect))
                left = rect.maxX + Spacing.xxs
            }
            let chevron = CGRect(
                x: left - Spacing.xxs + Spacing.xs, y: 0, width: IconSize.small.points, height: height)
            result.items.append(
                .symbol(
                    fold.isUnfolded ? .chevronUp : .chevronDown, frame: chevron, size: .small, color: .textSecondary,
                    rotation: 0))
            result.height = height
            return result
        }
    }
#endif
