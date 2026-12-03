#if os(macOS)
    import AppKit

    extension ConversationLayouts {
        /// The command that opens the chat of a sub-agent.
        public static func openAgentCommand(_ id: String) -> String { "agent/open/\(id)" }

        /// The command that shows or hides the prompt of a sub-agent under its line.
        public static func toggleAgentPromptCommand(_ id: String) -> String { "agent/prompt/\(id)" }

        /// The sub-agents the agent started: a grey title, then a line per agent with its state, its
        /// name and its task; a click opens the chat of that agent. The chevron of a line shows the
        /// whole prompt the agent sent in a well under it: `prompts` holds those open, by agent, laid
        /// out at `agentPromptWidth`.
        public static func agents(
            title: String, agents: [SubagentSummary], prompts: [String: RowLayout] = [:], width: CGFloat
        ) -> RowLayout {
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
                let prompt = agent.prompt.isEmpty ? nil : prompts[agent.id]
                let line = agentLine(
                    agent, isOpen: prompt != nil, left: textX, top: top, right: width - padding.width)
                result.append(line)
                top += line.height
                if let prompt {
                    top += Spacing.xs
                    let well = peerWell(
                        title: String(localized: "Prompt", bundle: #bundle), body: prompt,
                        width: agentPromptWellWidth(width))
                    result.append(well.offset(right: textX, down: top))
                    top += well.height
                }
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
        /// its chat, then the chevron that shows its prompt.
        private static func agentLine(
            _ agent: SubagentSummary, isOpen: Bool, left: CGFloat, top: CGFloat, right: CGFloat
        ) -> RowLayout {
            var result = RowLayout(width: right, height: 0)
            let name = TextBlock(NativeText.label(agent.name, style: .heading), width: right - left, selectable: false)
            let chevronWidth = agent.prompt.isEmpty ? 0 : Size.smallControl + Spacing.s
            let room = right - left - IconSize.medium.points - Spacing.s * 2 - name.size.width - chevronWidth
            let clock = fittingClock(agent.status == .working ? agent.clock : nil, room: room, gap: Spacing.s)
            let taskWidth = max(room - (clock.map { $0.width + Spacing.s } ?? 0), 1)
            let task = TextBlock(
                NativeText.label(agent.task, style: .heading, color: .textSecondary, weight: .regular),
                width: taskWidth,
                maximumLines: 1, lineBreak: .byTruncatingTail, selectable: false)
            let height = max(name.size.height, IconSize.medium.points)
            let status = CGRect(x: left, y: top, width: IconSize.medium.points, height: height)
            if let item = statusItem(agent.status, in: status) { result.items.append(item) }
            let nameLeft = status.maxX + Spacing.s
            result.items.append(
                .text(name, origin: CGPoint(x: nameLeft, y: top + (height - name.size.height) / 2), clip: nil))
            let taskLeft = nameLeft + name.size.width + Spacing.s
            result.items.append(
                .text(task, origin: CGPoint(x: taskLeft, y: top + (height - task.size.height) / 2), clip: nil))
            if let clock {
                let clockLeft = task.size.width > 0 ? taskLeft + task.size.width + Spacing.s : taskLeft
                let frame = CGRect(x: clockLeft, y: top, width: clock.width, height: height)
                result.items.append(.clock(clock.clock, frame: frame, color: .textSecondary))
            }
            // The whole line takes the click, from under the icon of the title.
            let frame = CGRect(x: Spacing.m, y: top, width: right - Spacing.m, height: height)
            result.hits.append(
                RowHit(frame, action: .command(openAgentCommand(agent.id)), label: AccessibilityText.agent(agent)))
            if !agent.prompt.isEmpty {
                // Over the line, the chevron takes its own click: the last hit wins.
                let chevron = CGRect(
                    x: right - Size.smallControl, y: top + (height - Size.smallControl) / 2, width: Size.smallControl,
                    height: Size.smallControl)
                result.items.append(
                    .symbol(
                        isOpen ? .chevronUp : .chevronDown, frame: chevron, size: .small, color: .textSecondary,
                        rotation: 0))
                result.hits.append(
                    RowHit(
                        chevron, action: .command(toggleAgentPromptCommand(agent.id)),
                        label: String(localized: "Prompt of \(agent.name)", bundle: #bundle), hoverFill: .fill,
                        help: String(localized: "Prompt", bundle: #bundle), isExpanded: isOpen))
            }
            result.height = height
            return result
        }

        /// The width the prompt of a sub-agent laid out at width takes, in its well.
        public static func agentPromptWidth(_ width: CGFloat) -> CGFloat {
            wellBodyWidth(agentPromptWellWidth(width))
        }

        /// The width of the well of the prompt of a sub-agent: from under the names to the side.
        private static func agentPromptWellWidth(_ width: CGFloat) -> CGFloat {
            max(width - Spacing.m * 2 - IconSize.medium.points - Spacing.s, 1)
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
