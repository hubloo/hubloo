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

        /// The key of the slot of the open detail of a line.
        public static func detailSlot(_ id: String) -> String { "tool/detail/\(id)" }

        /// Consecutive small actions, one line each, the detail of an open one under it.
        public static func tools(_ lines: [ToolLine], width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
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
            result.height = top
            return result
        }

        /// The icon of the outcome of a tool: a spinner while it runs, a check or a cross once done.
        private static func outcomeItem(_ outcome: ToolResult, in rect: CGRect) -> DrawItem {
            switch outcome {
            case .running:
                .spinner(rect.insetBy(dx: 0, dy: (rect.height - IconSize.small.points) / 2), color: .textSecondary)
            case .succeeded: .symbol(.done, frame: rect, size: .medium, color: .success, rotation: 0)
            case .failed: .symbol(.failed, frame: rect, size: .medium, color: .danger, rotation: 0)
            }
        }

        private static func toolLine(_ content: ToolRowContent, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let padding = CGSize(width: Spacing.sm, height: Spacing.xxs)
            var left = padding.width
            let lineHeight = ceil(NativeFont.style(.heading).boundingRectForFont.height)
            let height = max(lineHeight, IconSize.medium.points) + padding.height * 2
            let icon = CGRect(x: left, y: 0, width: IconSize.medium.slot, height: height)
            result.items.append(
                .symbol(content.kind.symbol, frame: icon, size: .medium, color: .textSecondary, rotation: 0))
            left = icon.maxX + Spacing.xs
            var trailing: [TextBlock] = []
            var leading: [TextBlock] = []
            if let verb = content.verb {
                leading.append(
                    TextBlock(
                        NativeText.label(verb, style: .heading, color: .textSecondary, weight: .regular), width: width,
                        selectable: false))
            }
            if let count = content.count {
                trailing.append(
                    TextBlock(
                        NativeText.label("· \(count)", style: .heading, color: .textSecondary, weight: .regular),
                        width: width, selectable: false))
            }
            let resultWidth: CGFloat = content.result == nil ? 0 : IconSize.medium.points + Spacing.xs
            let fixed =
                leading.reduce(0) { $0 + $1.size.width + Spacing.xxs }
                + trailing.reduce(0) { $0 + $1.size.width + Spacing.xxs }
            let subjectWidth = max(width - left - padding.width - fixed - resultWidth, 1)
            let subject = TextBlock(
                NativeText.label(content.subject, style: content.mono ? .mono : .heading, weight: .medium),
                width: subjectWidth,
                maximumLines: 1, lineBreak: .byTruncatingMiddle, selectable: false)
            for block in leading + [subject] + trailing {
                result.items.append(
                    .text(block, origin: CGPoint(x: left, y: (height - block.size.height) / 2), clip: nil))
                left += block.size.width + Spacing.xxs
            }
            if let outcome = content.result {
                let rect = CGRect(
                    x: left - Spacing.xxs + Spacing.xs, y: 0, width: IconSize.medium.points, height: height)
                result.items.append(outcomeItem(outcome, in: rect))
            }
            result.height = height
            return result
        }
    }
#endif
