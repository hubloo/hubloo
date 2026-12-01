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
                NativeText.label(title, style: .heading, color: .textSecondary, weight: .regular), width: inner)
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
            let name = TextBlock(NativeText.label(agent.name, style: .heading), width: right - left)
            let taskWidth = max(right - left - IconSize.medium.points - Spacing.s * 2 - name.size.width, 1)
            let task = TextBlock(
                NativeText.label(agent.task, style: .heading, color: .textSecondary, weight: .regular),
                width: taskWidth,
                maximumLines: 1, lineBreak: .byTruncatingTail)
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
            let titleBlock = TextBlock(NativeText.label(title, style: .heading), width: width)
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
