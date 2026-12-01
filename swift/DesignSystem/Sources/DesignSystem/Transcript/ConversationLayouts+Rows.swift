#if os(macOS)
    import AppKit

    extension ConversationLayouts {
        /// The command that opens the chat of a sub-agent.
        public static func openAgentCommand(_ id: String) -> String { "agent/open/\(id)" }

        /// The sub-agents the agent started: a grey title, then a line per agent with its state, its
        /// name and its task; a click opens the chat of that agent.
        public static func agents(title: String, agents: [SubagentSummary], width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let padding = CGSize(width: Spacing.m, height: Spacing.s)
            let inner = width - padding.width * 2
            var top = padding.height
            let titleBlock = TextBlock(
                NativeText.label(title, style: .heading, color: .textSecondary, weight: .regular), width: inner,
                selectable: false)
            let titleHeight = max(titleBlock.size.height, IconSize.medium.points)
            result.items.append(
                .symbol(
                    .agents,
                    frame: CGRect(x: padding.width, y: top, width: IconSize.medium.points, height: titleHeight),
                    size: .medium,
                    color: .textSecondary, rotation: 0))
            let textX = padding.width + IconSize.medium.points + Spacing.s
            result.items.append(
                .text(
                    titleBlock, origin: CGPoint(x: textX, y: top + (titleHeight - titleBlock.size.height) / 2),
                    clip: nil))
            top += titleHeight
            for agent in agents {
                top += Spacing.xs
                let line = agentLine(agent, left: textX, top: top, right: width - padding.width)
                result.append(line)
                top += line.height
            }
            top += padding.height
            result.items.insert(
                .fill(CGRect(x: 0, y: 0, width: width, height: top), radius: Radius.card, color: .surfaceSecondary),
                at: 0
            )
            result.height = top
            return result
        }

        /// The line of a sub-agent from left to right: its state, its name and its task, which opens
        /// its chat.
        private static func agentLine(_ agent: SubagentSummary, left: CGFloat, top: CGFloat, right: CGFloat)
            -> RowLayout
        {
            var result = RowLayout(width: right, height: 0)
            let name = TextBlock(NativeText.label(agent.name, style: .heading), width: right - left, selectable: false)
            let taskWidth = max(right - left - IconSize.medium.points - Spacing.s * 2 - name.size.width, 1)
            let task = TextBlock(
                NativeText.label(agent.task, style: .heading, color: .textSecondary, weight: .regular),
                width: taskWidth,
                maximumLines: 1, lineBreak: .byTruncatingTail, selectable: false)
            let height = max(name.size.height, IconSize.medium.points)
            let status = CGRect(x: left, y: top, width: IconSize.medium.points, height: height)
            if agent.status == .working {
                let ring = status.insetBy(dx: 0, dy: (height - IconSize.medium.points) / 2)
                result.items.append(.spinner(ring, color: .accent))
            } else if let symbol = agent.status.symbol {
                result.items.append(
                    .symbol(symbol, frame: status, size: .medium, color: NativeColor(agent.status), rotation: 0))
            }
            let nameLeft = status.maxX + Spacing.s
            result.items.append(
                .text(name, origin: CGPoint(x: nameLeft, y: top + (height - name.size.height) / 2), clip: nil))
            let taskLeft = nameLeft + name.size.width + Spacing.s
            result.items.append(
                .text(task, origin: CGPoint(x: taskLeft, y: top + (height - task.size.height) / 2), clip: nil))
            // The whole line takes the click, from under the icon of the title.
            let frame = CGRect(x: Spacing.m, y: top, width: right - Spacing.m, height: height)
            result.hits.append(
                RowHit(frame, action: .command(openAgentCommand(agent.id)), label: AccessibilityText.agent(agent)))
            result.height = height
            return result
        }

        /// The plan the agent proposes: a "Plan" header, then the plan in a well.
        public static func plan(_ body: RowLayout, title: String? = nil, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let inset = Spacing.inset
            let title = title ?? String(localized: "Plan", bundle: #bundle)
            let titleBlock = TextBlock(NativeText.label(title, style: .heading), width: width, selectable: false)
            let headerHeight = max(titleBlock.size.height, IconSize.medium.points) + Spacing.xs * 2
            let iconX = inset + Spacing.sm
            result.items.append(
                .symbol(
                    .plan, frame: CGRect(x: iconX, y: inset, width: IconSize.medium.points, height: headerHeight),
                    size: .medium,
                    color: .textSecondary, rotation: 0))
            result.items.append(
                .text(
                    titleBlock,
                    origin: CGPoint(
                        x: iconX + IconSize.medium.points + Spacing.s,
                        y: inset + (headerHeight - titleBlock.size.height) / 2),
                    clip: nil))
            let wellY = inset + headerHeight
            let well = CGRect(x: inset, y: wellY, width: width - inset * 2, height: body.height + Spacing.s * 2)
            result.items.append(.fill(well, radius: Radius.well, color: .surfaceWell))
            result.append(body.offset(right: inset + Spacing.m, down: wellY + Spacing.s))
            let group = CGRect(x: 0, y: 0, width: width, height: well.maxY + inset)
            result.items.insert(.fill(group, radius: Radius.card, color: .surfaceSecondary), at: 0)
            result.height = group.height
            return result
        }

        /// The width of the body of a plan laid out at width.
        public static func planBodyWidth(_ width: CGFloat) -> CGFloat {
            max(width - Spacing.inset * 2 - Spacing.m * 2, 1)
        }

        /// The command that opens or closes the summary under the mark of a compaction.
        public static let toggleCompactionCommand = "compaction/toggle"

        /// The mark across the conversation where the agent compacted it: a hairline on each side
        /// of its title, and under it, while it is open, the summary the agent reads in place of the
        /// rows above, laid out at `wellBodyWidth`. A mark without a summary opens nothing.
        public static func compaction(title: String, summary: RowLayout?, isOpen: Bool, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let label = TextBlock(
                NativeText.label(title, style: .subtitle, color: .textSecondary), width: width, selectable: false)
            let icon = IconSize.small.points
            let height = max(label.size.height, icon) + Spacing.xxs * 2
            let hasSummary = summary != nil
            let middle = icon + Spacing.xxs + label.size.width + (hasSummary ? Spacing.xxs + icon : 0)
            let middleLeft = ((width - middle) / 2).rounded(.down)
            let ruleWidth = max(middleLeft - Spacing.s, 0)
            let ruleTop = (height / 2).rounded(.down)
            result.items += [
                .fill(
                    CGRect(x: 0, y: ruleTop, width: ruleWidth, height: Spacing.hairline), radius: 0, color: .separator),
                .fill(
                    CGRect(x: width - ruleWidth, y: ruleTop, width: ruleWidth, height: Spacing.hairline), radius: 0,
                    color: .separator),
                .symbol(
                    .compacted, frame: CGRect(x: middleLeft, y: 0, width: icon, height: height), size: .small,
                    color: .textSecondary, rotation: 0),
                .text(
                    label, origin: CGPoint(x: middleLeft + icon + Spacing.xxs, y: (height - label.size.height) / 2),
                    clip: nil),
            ]
            if hasSummary {
                let chevron = CGRect(x: middleLeft + middle - icon, y: 0, width: icon, height: height)
                result.items.append(
                    .symbol(
                        isOpen ? .chevronUp : .chevronDown, frame: chevron, size: .small, color: .textSecondary,
                        rotation: 0))
                result.hits.append(
                    RowHit(
                        CGRect(x: 0, y: 0, width: width, height: height), action: .command(toggleCompactionCommand),
                        label: title, isExpanded: isOpen))
            }
            result.height = height
            if isOpen, let summary {
                let well = CGRect(x: 0, y: height + Spacing.s, width: width, height: summary.height + Spacing.s * 2)
                result.items.append(.fill(well, radius: Radius.well, color: .surfaceWell))
                result.append(summary.offset(right: Spacing.m, down: well.minY + Spacing.s))
                result.height = well.maxY
            }
            return result
        }

        /// The width of the content of a well laid out at width.
        public static func wellBodyWidth(_ width: CGFloat) -> CGFloat {
            max(width - Spacing.m * 2, 1)
        }

        /// A line of the service, grey and centered.
        public static func notice(_ text: String, width: CGFloat) -> RowLayout {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attributed = NSMutableAttributedString(
                attributedString: NativeText.label(text, style: .subtitle, color: .textSecondary))
            attributed.addAttribute(
                .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: attributed.length))
            let block = TextBlock(attributed, width: width)
            return RowLayout(width: width, height: block.size.height, items: [.text(block, origin: .zero, clip: nil)])
        }
    }
#endif
